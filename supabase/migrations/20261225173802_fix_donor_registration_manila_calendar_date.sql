-- Enforce donor-registration identity documents in the database, not only in UI.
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
  -- Date-only rules follow the chapter's Asia/Manila calendar, not database UTC.
  v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;

  select * into v_user from public.profiles
  where id = auth.uid() and deleted_at is null for update;
  if not found then raise exception 'profile_not_found'; end if;

  if not (
    v_user.role in ('user'::public.user_role, 'recipient'::public.user_role)
    or (v_user.role = 'donor'::public.user_role and not v_user.blood_card_verified)
  ) then raise exception 'donor_registration_not_allowed'; end if;

  if not exists (
    select 1 from public.donor_registration_documents document
    join storage.objects object
      on object.bucket_id = 'donor-registration-documents'
     and object.name = document.storage_path
    where document.user_id = auth.uid()
      and document.document_kind = 'government_id'
  ) then raise exception 'government_or_school_id_required'; end if;

  if p_has_existing_card and (
    nullif(btrim(coalesce(p_card_number,'')), '') is null
    or not exists (
      select 1 from public.donor_registration_documents document
      join storage.objects object
        on object.bucket_id = 'donor-registration-documents'
       and object.name = document.storage_path
      where document.user_id = auth.uid()
        and document.document_kind = 'prc_donor_card'
    )
  ) then raise exception 'prc_donor_card_document_and_number_required'; end if;

  select
    coalesce((select min_age from public.chapter_settings where id = 1), 18),
    coalesce((select max_age from public.chapter_settings where id = 1), 65),
    coalesce((select min_weight_kg from public.chapter_settings where id = 1), 50)
  into v_min_age, v_max_age, v_min_weight;

  if p_birth_date is null
     or p_birth_date > v_today - make_interval(years => v_min_age)
     or p_birth_date < v_today - make_interval(years => v_max_age) then
    raise exception 'donor_age_out_of_range';
  end if;
  if p_weight_kg is null or p_weight_kg < v_min_weight or p_weight_kg > 300 then
    raise exception 'donor_weight_out_of_range';
  end if;
  if p_preferred_visit is not null and p_preferred_visit < v_today then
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
            'PRC blood donor card','Valid government or school ID',
            'Chapter screening before the next donation'
          ]::text[]
          else array[
            'Valid government or school ID','Chapter interview and physical examination',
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
          'PRC blood donor card','Valid government or school ID',
          'Chapter screening before the next donation'
        ]::text[]
        else array[
          'Valid government or school ID','Chapter interview and physical examination',
          'Blood typing and infection screening'
        ]::text[]
      end
    )
    returning * into v_application;
  end if;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary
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
