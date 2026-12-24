create or replace function public.verify_donor_card(p_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = 'public', 'pg_temp'
as $function$
declare
  v_actor_id uuid := auth.uid();
  v_actor_alias text;
  v_subject_alias text;
begin
  if v_actor_id is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;
  if not exists (
    select 1 from public.donor_applications application
    where application.user_id = p_user_id
      and application.status in (
        'pending'::public.donor_application_status,
        'documents_requested'::public.donor_application_status
      )
  ) then
    raise exception 'donor_application_required';
  end if;
  select alias into v_actor_alias
  from public.profiles
  where id = v_actor_id and deleted_at is null;
  if not found then raise exception 'staff_profile_unavailable'; end if;

  update public.profiles
  set role = 'donor'::public.user_role,
      status = case
        when status = 'unverified'::public.account_status
          then 'verified'::public.account_status
        else status
      end,
      blood_card_verified = true,
      updated_at = now()
  where id = p_user_id
    and deleted_at is null
    and role in ('user'::public.user_role, 'recipient'::public.user_role, 'donor'::public.user_role)
    and status <> 'suspended'::public.account_status
    and blood_card_verified = false
  returning alias into v_subject_alias;
  if not found then return false; end if;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, subject_alias_snapshot, summary, metadata
  ) values (
    'verification'::public.activity_kind, v_actor_id, p_user_id,
    v_actor_alias, v_subject_alias,
    'Verified the donor registration for ' || v_subject_alias,
    jsonb_build_object('action', 'verify_donor_card')
  );
  return true;
end;
$function$;
revoke all on function public.verify_donor_card(uuid) from public, anon, authenticated;

create or replace function public.decide_donor_application(
  p_application_id uuid,
  p_status public.donor_application_status,
  p_note text default null,
  p_requested_documents text[] default null
)
returns boolean
language plpgsql
security definer
set search_path = 'public', 'pg_temp'
as $function$
declare
  v_application public.donor_applications;
  v_actor_alias text;
  v_subject_alias text;
  v_documents text[];
begin
  if auth.uid() is null or not public.is_staff() then raise exception 'staff_only'; end if;
  if p_status not in (
    'documents_requested'::public.donor_application_status,
    'verified'::public.donor_application_status,
    'rejected'::public.donor_application_status
  ) then raise exception 'invalid_application_decision'; end if;
  if length(coalesce(p_note, '')) > 1000 then raise exception 'application_note_too_long'; end if;

  select * into v_application from public.donor_applications
  where id = p_application_id for update;
  if v_application.id is null then raise exception 'application_not_found'; end if;
  if v_application.status not in (
    'pending'::public.donor_application_status,
    'documents_requested'::public.donor_application_status
  ) then raise exception 'application_already_decided'; end if;

  select alias into v_actor_alias from public.profiles
  where id = auth.uid() and deleted_at is null;
  select alias into v_subject_alias from public.profiles
  where id = v_application.user_id and deleted_at is null;
  if v_subject_alias is null then raise exception 'applicant_profile_not_found'; end if;

  v_documents := coalesce(p_requested_documents, v_application.requested_documents);
  if p_status = 'documents_requested'::public.donor_application_status
     and coalesce(cardinality(v_documents), 0) = 0 then
    raise exception 'requested_documents_required';
  end if;

  if p_status = 'verified'::public.donor_application_status then
    if not public.verify_donor_card(v_application.user_id) then
      raise exception 'donor_card_verification_failed';
    end if;
  end if;

  -- Rejection leaves the applicant's existing account role, verification
  -- status and warning state unchanged.
  update public.donor_applications
  set status = p_status,
      staff_note = nullif(btrim(coalesce(p_note, '')), ''),
      requested_documents = v_documents,
      decided_by = auth.uid(),
      decided_at = now(),
      updated_at = now()
  where id = p_application_id;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot, subject_alias_snapshot, summary, metadata
  ) values (
    'application'::public.activity_kind,
    auth.uid(),
    v_application.user_id,
    coalesce(v_actor_alias, ''),
    v_subject_alias,
    case p_status
      when 'verified'::public.donor_application_status
        then 'Verified donor registration for ' || v_subject_alias
      when 'documents_requested'::public.donor_application_status
        then 'Requested more donor documents from ' || v_subject_alias
      else 'Declined donor registration for ' || v_subject_alias
    end,
    jsonb_build_object('application_id', p_application_id, 'status', p_status::text,
      'requested_documents', v_documents)
  );
  return true;
end;
$function$;
