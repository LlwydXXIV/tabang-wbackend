begin;

create or replace function public.request_suspension_review(
  p_message text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_user public.profiles;
  v_name text;
  v_message text := nullif(btrim(coalesce(p_message, '')), '');
  v_body text;
  v_recipients integer := 0;
  v_inserted integer := 0;
begin
  if auth.uid() is null then
    raise exception 'not_authenticated';
  end if;
  if length(coalesce(v_message, '')) > 1000 then
    raise exception 'review_message_too_long';
  end if;
  if length(coalesce(v_message, '')) < 10 then
    raise exception 'review_message_too_short';
  end if;

  select profile.* into v_user
  from public.profiles as profile
  where profile.id = auth.uid() and profile.deleted_at is null
  for update;
  if not found then raise exception 'profile_not_found'; end if;
  if v_user.status <> 'suspended'::public.account_status then
    raise exception 'account_not_suspended';
  end if;

  v_name := coalesce(
    nullif(btrim(v_user.full_name), ''),
    nullif(btrim(v_user.alias), ''),
    'Suspended member'
  );
  v_body := left(
    v_name || ' (@' || v_user.alias ||
    ') requested a review of their suspended account. ' ||
    'Recorded suspension reason: ' ||
    coalesce(nullif(btrim(v_user.suspension_reason), ''), 'No reason recorded.') ||
    ' Member message: ' || v_message,
    1000
  );

  update public.notifications as notification
  set body = v_body,
      read_at = null,
      created_at = now()
  where notification.entity_table = 'profiles'
    and notification.entity_id = v_user.id
    and notification.title = 'Suspension review requested'
    and notification.created_at > now() - interval '24 hours'
    and notification.user_id in (
      select staff.id
      from public.profiles as staff
      where staff.role in ('staff'::public.user_role, 'admin'::public.user_role)
        and staff.status <> 'suspended'::public.account_status
        and staff.deleted_at is null
        and (
          v_user.role in ('user'::public.user_role, 'donor'::public.user_role, 'recipient'::public.user_role)
          or staff.role = 'admin'::public.user_role
        )
    );
  get diagnostics v_recipients = row_count;

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  )
  select
    staff.id,
    'system'::public.notification_kind,
    'Suspension review requested',
    v_body,
    'profiles',
    v_user.id
  from public.profiles as staff
  where staff.role in ('staff'::public.user_role, 'admin'::public.user_role)
    and staff.status <> 'suspended'::public.account_status
    and staff.deleted_at is null
    and (
      v_user.role in ('user'::public.user_role, 'donor'::public.user_role, 'recipient'::public.user_role)
      or staff.role = 'admin'::public.user_role
    )
    and not exists (
      select 1
      from public.notifications as notification
      where notification.user_id = staff.id
        and notification.entity_table = 'profiles'
        and notification.entity_id = v_user.id
        and notification.title = 'Suspension review requested'
        and notification.created_at > now() - interval '24 hours'
    );
  get diagnostics v_inserted = row_count;
  v_recipients := v_recipients + v_inserted;
  return v_recipients > 0;
end;
$function$;

revoke all on function public.request_suspension_review(text)
  from public, anon;
grant execute on function public.request_suspension_review(text)
  to authenticated;

commit;
