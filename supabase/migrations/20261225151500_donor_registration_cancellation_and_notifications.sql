-- Applicant-only cancellation for pending registrations, preserving history.
alter table public.donor_applications
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancelled_by uuid references public.profiles(id);

create index if not exists donor_applications_active_user_idx
  on public.donor_applications(user_id, submitted_at desc)
  where cancelled_at is null;

create or replace function public.cancel_donor_application(p_application_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_application public.donor_applications;
  v_actor_name text;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;

  select * into v_application
  from public.donor_applications
  where id = p_application_id
    and user_id = auth.uid()
    and cancelled_at is null
    and status in (
      'pending'::public.donor_application_status,
      'documents_requested'::public.donor_application_status
    )
  for update;

  if v_application.id is null then return false; end if;

  update public.donor_applications
  set cancelled_at = now(), cancelled_by = auth.uid(), updated_at = now()
  where id = p_application_id;

  select coalesce(nullif(btrim(full_name), ''), nullif(btrim(alias), ''), 'Applicant')
  into v_actor_name
  from public.profiles where id = auth.uid();

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'application'::public.activity_kind,
    auth.uid(), auth.uid(), v_actor_name, v_actor_name,
    'Cancelled donor registration ' || p_application_id::text,
    jsonb_build_object('action', 'cancel_donor_application', 'application_id', p_application_id)
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    auth.uid(), 'application'::public.notification_kind,
    'Donor registration cancelled',
    'Your unapproved donor registration was cancelled. You can start a new registration from Donor Hub.',
    'donor_applications', p_application_id
  );
  return true;
end;
$function$;

revoke all on function public.cancel_donor_application(uuid) from public, anon;
grant execute on function public.cancel_donor_application(uuid) to authenticated;

-- Keep the open application request notification in sync when staff edits the
-- requested items without changing the application status.
create or replace function public.notify_donor_application_owner()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_actor_name text;
  v_document_list text;
  v_title text;
  v_body text;
  v_documents_changed boolean;
begin
  v_documents_changed :=
    new.requested_documents is distinct from old.requested_documents
    or new.decided_by is distinct from old.decided_by;

  if new.status is not distinct from old.status
     and not (
       new.status = 'documents_requested'::public.donor_application_status
       and v_documents_changed
     )
  then
    return new;
  end if;

  select coalesce(
    nullif(btrim(profile.full_name), ''),
    nullif(btrim(profile.alias), ''),
    'Chapter staff'
  )
  into v_actor_name
  from public.profiles profile
  where profile.id = new.decided_by and profile.deleted_at is null;

  v_actor_name := coalesce(v_actor_name, 'Chapter staff');
  v_document_list := nullif(array_to_string(new.requested_documents, ', '), '');

  v_title := case new.status::text
    when 'verified' then 'Donor application approved'
    when 'documents_requested' then 'More documents requested'
    when 'rejected' then 'Donor application not accepted'
    else 'Donor application updated'
  end;

  v_body := case new.status::text
    when 'verified' then
      'Your donor application was approved by ' || v_actor_name ||
      '. Your account is now registered as a donor.'
    when 'documents_requested' then
      'Additional documents were requested by ' || v_actor_name ||
      case when v_document_list is null then '.'
        else ': ' || v_document_list || '.' end ||
      ' Open Donor Hub to review the requirements.'
    when 'rejected' then
      'Your donor application was not accepted by ' || v_actor_name ||
      '. Your previous account type remains unchanged.'
    else
      'Your donor application was updated by ' || v_actor_name ||
      '. Open Donor Hub to review its status.'
  end;

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  )
  select new.user_id, 'application'::public.notification_kind,
    v_title, left(v_body, 1000), 'donor_applications', new.id
  where exists (
    select 1 from public.profiles profile
    where profile.id = new.user_id and profile.deleted_at is null
  );
  return new;
end;
$function$;

drop trigger if exists donor_applications_notify_owner on public.donor_applications;
create trigger donor_applications_notify_owner
after update of status, requested_documents, decided_by
on public.donor_applications
for each row execute function public.notify_donor_application_owner();

-- Do not overwrite a withdrawn application on the next submission.
create or replace function public.submit_donor_application(
  p_has_existing_card boolean,
  p_card_number text default null,
  p_blood_type public.blood_type default null,
  p_birth_date date default null,
  p_weight_kg numeric default null,
  p_preferred_visit date default null,
  p_note text default null
)
returns public.donor_applications
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_user public.profiles%rowtype;
  v_application public.donor_applications%rowtype;
  v_min_age integer;
  v_max_age integer;
  v_min_weight numeric;
  v_open_application_id uuid;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;

  select * into v_user from public.profiles
  where id = auth.uid() and deleted_at is null for update;
  if not found then raise exception 'profile_not_found'; end if;

  if not (
    v_user.role in ('user'::public.user_role, 'recipient'::public.user_role)
    or (v_user.role = 'donor'::public.user_role and not v_user.blood_card_verified)
  ) then
    raise exception 'donor_registration_not_allowed';
  end if;

  select
    coalesce((select min_age from public.chapter_settings where id = 1), 18),
    coalesce((select max_age from public.chapter_settings where id = 1), 65),
    coalesce((select min_weight_kg from public.chapter_settings where id = 1), 50)
  into v_min_age, v_max_age, v_min_weight;

  if p_birth_date is null
     or p_birth_date > current_date - make_interval(years => v_min_age)
     or p_birth_date < current_date - make_interval(years => v_max_age) then
    raise exception 'donor_age_out_of_range';
  end if;
  if p_weight_kg is null or p_weight_kg < v_min_weight or p_weight_kg > 300 then
    raise exception 'donor_weight_out_of_range';
  end if;
  if p_preferred_visit is not null and p_preferred_visit < current_date then
    raise exception 'preferred_visit_in_past';
  end if;
  if length(coalesce(p_card_number, '')) > 100
     or length(coalesce(p_note, '')) > 1000 then
    raise exception 'donor_application_field_too_long';
  end if;

  update public.profiles
  set status = 'unverified'::public.account_status,
      blood_card_verified = false,
      blood_type = coalesce(p_blood_type, v_user.blood_type),
      birth_date = p_birth_date,
      weight_kg = p_weight_kg,
      is_available = case
        when v_user.role in ('user'::public.user_role, 'recipient'::public.user_role)
          then true
        else v_user.is_available
      end,
      updated_at = now()
  where id = auth.uid();

  select id into v_open_application_id
  from public.donor_applications
  where user_id = auth.uid()
    and cancelled_at is null
    and status in (
      'pending'::public.donor_application_status,
      'documents_requested'::public.donor_application_status
    )
  order by submitted_at desc
  limit 1
  for update;

  if v_open_application_id is not null then
    update public.donor_applications
    set submitted_at = now(),
        status = 'pending'::public.donor_application_status,
        has_existing_card = p_has_existing_card,
        card_number = case when p_has_existing_card then nullif(btrim(p_card_number), '') else null end,
        preferred_visit = p_preferred_visit,
        note = nullif(btrim(p_note), ''),
        requested_documents = case
          when p_has_existing_card then array[
            'PRC blood donor card',
            'Valid government or school ID',
            'Chapter screening before the next donation'
          ]::text[]
          else array[
            'Valid government or school ID',
            'Chapter interview and physical examination',
            'Blood typing and infection screening'
          ]::text[]
        end,
        staff_note = null,
        decided_by = null,
        decided_at = null,
        updated_at = now()
    where id = v_open_application_id
    returning * into v_application;
  else
    insert into public.donor_applications (
      user_id, has_existing_card, card_number, preferred_visit, note, requested_documents
    ) values (
      auth.uid(),
      p_has_existing_card,
      case when p_has_existing_card then nullif(btrim(p_card_number), '') else null end,
      p_preferred_visit,
      nullif(btrim(p_note), ''),
      case
        when p_has_existing_card then array[
          'PRC blood donor card',
          'Valid government or school ID',
          'Chapter screening before the next donation'
        ]::text[]
        else array[
          'Valid government or school ID',
          'Chapter interview and physical examination',
          'Blood typing and infection screening'
        ]::text[]
      end
    )
    returning * into v_application;
  end if;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, subject_alias_snapshot, summary
  ) values (
    'application'::public.activity_kind, auth.uid(), auth.uid(),
    v_user.alias, v_user.alias, 'Submitted a donor registration'
  );

  perform public.refresh_donor_directory(auth.uid());
  return v_application;
end;
$function$;

revoke all on function public.submit_donor_application(
  boolean, text, public.blood_type, date, numeric, date, text
) from public, anon;
grant execute on function public.submit_donor_application(
  boolean, text, public.blood_type, date, numeric, date, text
) to authenticated;
