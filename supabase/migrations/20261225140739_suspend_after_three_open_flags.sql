-- Suspension threshold is three open flags, regardless of reason or reporter.
create or replace function public.auto_suspend_account_after_reports()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_target public.profiles;
  v_flag_count integer;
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

  select count(*)::integer into v_flag_count
  from public.user_reports
  where reported_user_id = new.reported_user_id
    and status = 'open'::public.report_status;

  if v_flag_count < 3 then return new; end if;

  v_subject_name := coalesce(
    nullif(btrim(v_target.full_name), ''),
    nullif(btrim(v_target.alias), ''),
    'Community member'
  );

  update public.profiles
  set status = 'suspended'::public.account_status,
      suspension_reason = 'Automatically suspended after three open community flags.',
      updated_at = now()
  where id = new.reported_user_id;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'suspension'::public.activity_kind, null, new.reported_user_id,
    'TABANG moderation system', v_subject_name,
    'Automatically suspended ' || v_subject_name ||
      ' after ' || v_flag_count || ' open community flags',
    jsonb_build_object(
      'action', 'automatic_report_suspension',
      'open_flag_count', v_flag_count,
      'triggering_report_id', new.id
    )
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    new.reported_user_id,
    'system'::public.notification_kind,
    'Account temporarily suspended',
    'Your account was automatically suspended after three open community flags. Chapter staff/admin can review the flags and reinstate your account.',
    'profiles', new.reported_user_id
  );

  perform public.refresh_donor_directory(new.reported_user_id);
  return new;
end;
$function$;

revoke all on function public.auto_suspend_account_after_reports()
  from public, anon, authenticated;
