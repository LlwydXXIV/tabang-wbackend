-- Identity-rich moderation notifications, three-report auto-suspension,
-- and explicit donor document-request notifications.

create or replace function public.set_account_status(
  p_user_id uuid,
  p_status public.account_status,
  p_reason text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_target public.profiles;
  v_actor public.profiles;
  v_next_status public.account_status;
  v_actor_name text;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_title text;
  v_body text;
begin
  if not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_user_id = auth.uid() then
    raise exception 'cannot_change_own_status';
  end if;

  select * into v_actor
  from public.profiles
  where id = auth.uid() and deleted_at is null;

  if v_actor.id is null then
    raise exception 'staff_profile_unavailable';
  end if;

  select * into v_target
  from public.profiles
  where id = p_user_id and deleted_at is null
  for update;

  if v_target.id is null then
    raise exception 'user_not_found';
  end if;

  if v_target.role in ('staff'::public.user_role, 'admin'::public.user_role)
     and not public.is_admin() then
    raise exception 'admin_required';
  end if;

  if p_status not in (
    'suspended'::public.account_status,
    'verified'::public.account_status,
    'unverified'::public.account_status
  ) then
    raise exception 'invalid_account_status';
  end if;

  v_next_status := case
    when p_status = 'verified'::public.account_status
      and v_target.role = 'donor'::public.user_role
      and not v_target.blood_card_verified
      then 'unverified'::public.account_status
    else p_status
  end;

  update public.profiles
  set status = v_next_status,
      suspension_reason = case
        when v_next_status = 'suspended'::public.account_status
          then v_reason
        else null
      end,
      warning_count = case
        when v_target.status = 'suspended'::public.account_status
          and v_next_status <> 'suspended'::public.account_status
          then 0
        else warning_count
      end,
      updated_at = now()
  where id = p_user_id;

  v_actor_name := coalesce(
    nullif(btrim(v_actor.full_name), ''),
    nullif(btrim(v_actor.alias), ''),
    'Chapter staff'
  );

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'suspension'::public.activity_kind,
    auth.uid(),
    p_user_id,
    v_actor_name,
    coalesce(nullif(btrim(v_target.full_name), ''), v_target.alias),
    case
      when v_next_status = 'suspended'::public.account_status
        then 'Suspended ' || v_target.alias
      else 'Reinstated ' || v_target.alias
    end,
    jsonb_build_object(
      'reason', v_reason,
      'action', case
        when v_next_status = 'suspended'::public.account_status
          then 'suspend'
        else 'reinstate'
      end,
      'actor_name', v_actor_name
    )
  );

  v_title := case
    when v_next_status = 'suspended'::public.account_status
      then 'Account suspended'
    else 'Account reinstated'
  end;
  v_body := case
    when v_next_status = 'suspended'::public.account_status
      then 'Your account was suspended by ' || v_actor_name ||
        case when v_reason is null then '.' else '. Reason: ' || v_reason end
    else 'Your account was reinstated by ' || v_actor_name ||
      '. You can sign in and use TABANG again.'
  end;

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    p_user_id,
    'system'::public.notification_kind,
    v_title,
    left(v_body, 1000),
    'profiles',
    p_user_id
  );

  perform public.refresh_donor_directory(p_user_id);
  return true;
end;
$function$;

revoke all on function public.set_account_status(uuid, public.account_status, text)
  from public, anon;
grant execute on function public.set_account_status(uuid, public.account_status, text)
  to authenticated;

-- Three distinct, still-open community reports trigger automatic suspension.
-- Counting distinct reporters prevents one account from escalating a target
-- by submitting repeated reports. Staff can dismiss reports and reinstate a
-- member after reviewing the case.
create or replace function public.auto_suspend_account_after_reports()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_target public.profiles;
  v_reporter_count integer;
  v_subject_name text;
begin
  select * into v_target
  from public.profiles
  where id = new.reported_user_id and deleted_at is null
  for update;

  if v_target.id is null
     or v_target.role in ('staff'::public.user_role, 'admin'::public.user_role)
     or v_target.status = 'suspended'::public.account_status
  then
    return new;
  end if;

  select count(distinct reporter_id)::integer
  into v_reporter_count
  from public.user_reports
  where reported_user_id = new.reported_user_id
    and status = 'open'::public.report_status;

  if v_reporter_count < 3 then
    return new;
  end if;

  v_subject_name := coalesce(
    nullif(btrim(v_target.full_name), ''),
    nullif(btrim(v_target.alias), ''),
    'Community member'
  );

  update public.profiles
  set status = 'suspended'::public.account_status,
      suspension_reason = 'Automatically suspended after three distinct open community reports.',
      updated_at = now()
  where id = new.reported_user_id;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'suspension'::public.activity_kind,
    null,
    new.reported_user_id,
    'TABANG moderation system',
    v_subject_name,
    'Automatically suspended ' || v_subject_name ||
      ' after ' || v_reporter_count || ' distinct open community reports',
    jsonb_build_object(
      'action', 'automatic_report_suspension',
      'distinct_open_reports', v_reporter_count,
      'triggering_report_id', new.id
    )
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    new.reported_user_id,
    'system'::public.notification_kind,
    'Account temporarily suspended',
    'Your account was automatically suspended after three distinct community members submitted reports. Chapter staff/admin can review the reports and reinstate your account.',
    'profiles',
    new.reported_user_id
  );

  perform public.refresh_donor_directory(new.reported_user_id);
  return new;
end;
$function$;

revoke all on function public.auto_suspend_account_after_reports()
  from public, anon, authenticated;

drop trigger if exists user_reports_auto_suspend_target on public.user_reports;
create trigger user_reports_auto_suspend_target
after insert on public.user_reports
for each row execute function public.auto_suspend_account_after_reports();

-- Tell the applicant exactly which items were requested and who requested
-- them. The notification stays in the applicant's private inbox.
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
begin
  if new.status is not distinct from old.status then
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
  select new.user_id,
    'application'::public.notification_kind,
    v_title,
    left(v_body, 1000),
    'donor_applications',
    new.id
  where exists (
    select 1 from public.profiles profile
    where profile.id = new.user_id and profile.deleted_at is null
  );

  return new;
end;
$function$;

revoke all on function public.notify_donor_application_owner()
  from public, anon, authenticated;
