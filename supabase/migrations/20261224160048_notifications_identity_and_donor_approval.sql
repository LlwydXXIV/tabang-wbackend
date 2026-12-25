-- Per-account notification inbox and safe public username projection.
create index if not exists notifications_user_created_idx
  on public.notifications (user_id, created_at desc);

drop policy if exists notifications_own on public.notifications;
drop policy if exists notifications_read on public.notifications;
create policy notifications_own on public.notifications
  for select to authenticated
  using (user_id = (select auth.uid()));
create policy notifications_read on public.notifications
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
revoke all on public.notifications from anon, public;
grant select, update on public.notifications to authenticated;

create or replace function public.mark_notification_read(p_notification_id uuid)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_rows integer;
begin
  update public.notifications
  set read_at = coalesce(read_at, now())
  where id = p_notification_id and user_id = auth.uid();
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;
revoke all on function public.mark_notification_read(uuid) from public, anon;
grant execute on function public.mark_notification_read(uuid) to authenticated;

create or replace function public.notify_chat_message_recipients()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.deleted_at is not null then return new; end if;
  insert into public.notifications (user_id, kind, title, body, entity_table, entity_id)
  select member.user_id, 'message'::public.notification_kind, 'New message',
    left(coalesce(nullif(btrim(new.sender_alias_snapshot), ''), 'TABANG member')
      || ': ' || coalesce(new.text, ''), 500),
    'chat_threads', new.thread_id
  from public.chat_thread_members member
  join public.profiles profile on profile.id = member.user_id
  where member.thread_id = new.thread_id
    and member.user_id <> new.sender_id
    and profile.deleted_at is null
    and profile.status <> 'suspended'::public.account_status
    and profile.notify_chat
    and profile.is_system is not true;
  return new;
end;
$function$;
revoke all on function public.notify_chat_message_recipients() from public, anon, authenticated;
drop trigger if exists chat_messages_notify_recipients on public.chat_messages;
create trigger chat_messages_notify_recipients
after insert on public.chat_messages
for each row execute function public.notify_chat_message_recipients();

create or replace function public.notify_new_donor_network_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.source <> 'donor_network'::public.request_source
     or not new.post_to_donor_network
     or new.status <> 'open'::public.request_status
     or new.deleted_at is not null then return new; end if;
  insert into public.notifications (user_id, kind, title, body, entity_table, entity_id)
  select profile.id, 'request'::public.notification_kind, 'New blood request',
    'A new blood request is available. Open Requests to review its details and compatibility.',
    'requests', new.id
  from public.profiles profile
  where profile.role = 'donor'::public.user_role
    and profile.id <> new.requester_id
    and profile.deleted_at is null
    and profile.status <> 'suspended'::public.account_status
    and profile.is_available
    and profile.notify_requests
    and profile.is_system is not true;
  return new;
end;
$function$;
revoke all on function public.notify_new_donor_network_request() from public, anon, authenticated;
drop trigger if exists requests_notify_donor_network on public.requests;
create trigger requests_notify_donor_network
after insert on public.requests
for each row execute function public.notify_new_donor_network_request();

create or replace function public.notify_request_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_title text;
  v_body text;
begin
  if new.status is not distinct from old.status then return new; end if;
  if new.status::text not in ('verified', 'rejected', 'fulfilled', 'cancelled', 'matched')
  then return new; end if;
  v_title := case new.status::text
    when 'verified' then 'Blood request approved'
    when 'rejected' then 'Blood request needs changes'
    when 'fulfilled' then 'Blood request fulfilled'
    when 'cancelled' then 'Blood request cancelled'
    else 'Blood request update' end;
  v_body := case new.status::text
    when 'verified' then 'Your blood request has been approved by chapter staff.'
    when 'rejected' then 'Chapter staff reviewed your blood request. Open Requests to read the review note.'
    when 'fulfilled' then 'Your blood request has been marked fulfilled.'
    when 'cancelled' then 'Your blood request has been cancelled.'
    else 'Your blood request now has a donor match. Open Requests to view the update.' end;
  insert into public.notifications (user_id, kind, title, body, entity_table, entity_id)
  select new.requester_id, 'system'::public.notification_kind, v_title, v_body, 'requests', new.id
  from public.profiles profile
  where profile.id = new.requester_id
    and profile.deleted_at is null
    and profile.status <> 'suspended'::public.account_status;
  return new;
end;
$function$;
revoke all on function public.notify_request_status_change() from public, anon, authenticated;
drop trigger if exists requests_notify_status_change on public.requests;
create trigger requests_notify_status_change
after update of status on public.requests
for each row execute function public.notify_request_status_change();

create or replace function public.notify_donor_application_staff()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  insert into public.notifications (user_id, kind, title, body, entity_table, entity_id)
  select profile.id, 'application'::public.notification_kind,
    'Donor application awaiting review',
    'A community member submitted a donor application. Open Users to review the registration.',
    'donor_applications', new.id
  from public.profiles profile
  where profile.role in ('staff'::public.user_role, 'admin'::public.user_role)
    and profile.deleted_at is null
    and profile.status <> 'suspended'::public.account_status
    and profile.is_system is not true;
  return new;
end;
$function$;
revoke all on function public.notify_donor_application_staff() from public, anon, authenticated;
drop trigger if exists donor_applications_notify_staff on public.donor_applications;
create trigger donor_applications_notify_staff
after insert on public.donor_applications
for each row execute function public.notify_donor_application_staff();

create or replace function public.notify_donor_application_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_title text;
  v_body text;
begin
  if new.status is not distinct from old.status then return new; end if;
  v_title := case new.status::text
    when 'verified' then 'Donor application approved'
    when 'documents_requested' then 'More documents requested'
    when 'rejected' then 'Donor application not accepted'
    else 'Donor application updated' end;
  v_body := case new.status::text
    when 'verified' then 'Your donor application was approved. Your account is now registered as a donor.'
    when 'documents_requested' then 'Chapter staff need additional documents. Open Donor Hub to review the requirements.'
    when 'rejected' then 'Your donor application was not accepted. Your previous account type remains unchanged.'
    else 'Your donor application has been updated. Open Donor Hub to review its status.' end;
  insert into public.notifications (user_id, kind, title, body, entity_table, entity_id)
  select new.user_id, 'application'::public.notification_kind, v_title, v_body,
    'donor_applications', new.id
  where exists (select 1 from public.profiles profile
    where profile.id = new.user_id and profile.deleted_at is null);
  return new;
end;
$function$;
revoke all on function public.notify_donor_application_owner() from public, anon, authenticated;
drop trigger if exists donor_applications_notify_owner on public.donor_applications;
create trigger donor_applications_notify_owner
after update of status on public.donor_applications
for each row execute function public.notify_donor_application_owner();

create or replace function public.notify_approved_blood_drive()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.approval <> 'approved'::public.drive_approval
     or (tg_op = 'UPDATE' and old.approval = 'approved'::public.drive_approval)
  then return new; end if;
  insert into public.notifications (user_id, kind, title, body, entity_table, entity_id)
  select profile.id, 'drive'::public.notification_kind, 'New approved blood drive',
    'A chapter blood drive has been approved. Open Community to view its schedule and venue.',
    'blood_drives', new.id
  from public.profiles profile
  where profile.role in ('user'::public.user_role, 'recipient'::public.user_role, 'donor'::public.user_role)
    and profile.deleted_at is null
    and profile.status <> 'suspended'::public.account_status
    and profile.notify_news
    and profile.is_system is not true;
  return new;
end;
$function$;
revoke all on function public.notify_approved_blood_drive() from public, anon, authenticated;
drop trigger if exists blood_drives_notify_approved on public.blood_drives;
create trigger blood_drives_notify_approved
after insert or update of approval on public.blood_drives
for each row execute function public.notify_approved_blood_drive();

-- "Show username publicly" controls whether the account's chosen alias is shown.
-- The legal full name is never a public-map/chat fallback.
create or replace function public.sync_public_identity_projections()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_display_name text;
begin
  v_display_name := case when new.show_real_name
    then coalesce(nullif(pg_catalog.btrim(new.alias), ''), new.public_handle)
    else new.public_handle end;

  update public.donor_directory_public
  set display_name = v_display_name
  where user_id = new.id;

  update public.chat_directory_public
  set alias = v_display_name,
      role = new.role,
      barangay = case when new.share_barangay then new.barangay else null::text end,
      photo_path = new.photo_path
  where user_id = new.id
    and new.deleted_at is null
    and new.status <> 'suspended'::public.account_status;

  update public.chat_thread_members m
  set alias_snapshot = case when t.group_name = 'FAQ & Needs'
    then new.public_handle else v_display_name end
  from public.chat_threads t
  where m.thread_id = t.id and m.user_id = new.id;

  update public.chat_messages m
  set sender_alias_snapshot = case when t.group_name = 'FAQ & Needs'
    then new.public_handle else v_display_name end
  from public.chat_threads t
  where m.thread_id = t.id and m.sender_id = new.id
    and m.sent_as_chapter is not true;

  update public.request_responses
  set donor_handle_snapshot = v_display_name
  where donor_id = new.id;

  update public.user_reports
  set reporter_alias_snapshot = case when reporter_id = new.id
        then new.public_handle else reporter_alias_snapshot end,
      reported_alias_snapshot = case when reported_user_id = new.id
        then v_display_name else reported_alias_snapshot end
  where reporter_id = new.id or reported_user_id = new.id;

  update public.project_feedback
  set reporter_public_handle = new.public_handle
  where reporter_id = new.id;

  if new.deleted_at is null and new.status <> 'suspended'::public.account_status then
    insert into public.chat_directory_public (user_id, alias, role, barangay, photo_path)
    values (new.id, v_display_name, new.role,
      case when new.share_barangay then new.barangay else null::text end,
      new.photo_path)
    on conflict (user_id) do update
    set alias = excluded.alias, role = excluded.role,
        barangay = excluded.barangay, photo_path = excluded.photo_path;
  else
    delete from public.chat_directory_public where user_id = new.id;
  end if;
  return new;
end;
$function$;

create or replace function public.sync_chat_member_public_identity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_group_name text;
  v_handle text;
  v_show_username boolean;
  v_username text;
begin
  select t.group_name into v_group_name
  from public.chat_threads t where t.id = new.thread_id;
  select p.public_handle, p.show_real_name,
         nullif(pg_catalog.btrim(p.alias), '')
  into v_handle, v_show_username, v_username
  from public.profiles p where p.id = new.user_id;
  if v_handle is null then return new; end if;
  if v_group_name = 'FAQ & Needs' then
    new.alias_snapshot := v_handle;
  elsif coalesce(v_show_username, false) then
    new.alias_snapshot := coalesce(v_username, v_handle);
  else
    new.alias_snapshot := v_handle;
  end if;
  return new;
end;
$function$;

create or replace function public.sync_chat_message_public_sender_handle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_group_name text;
  v_handle text;
  v_show_username boolean;
  v_username text;
begin
  if new.sent_as_chapter then return new; end if;
  select t.group_name into v_group_name
  from public.chat_threads t where t.id = new.thread_id;
  select p.public_handle, p.show_real_name,
         nullif(pg_catalog.btrim(p.alias), '')
  into v_handle, v_show_username, v_username
  from public.profiles p where p.id = new.sender_id;
  if v_handle is null then return new; end if;
  if v_group_name = 'FAQ & Needs' then
    new.sender_alias_snapshot := v_handle;
  elsif coalesce(v_show_username, false) then
    new.sender_alias_snapshot := coalesce(v_username, v_handle);
  else
    new.sender_alias_snapshot := v_handle;
  end if;
  return new;
end;
$function$;

-- Use username rather than legal full_name in request-response public snapshots.
do $migration$
declare v_definition text; v_updated text;
begin
  select pg_catalog.pg_get_functiondef(p.oid) into v_definition
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname = 'respond_to_request'
  limit 1;
  if v_definition is null then raise exception 'respond_to_request function not found'; end if;
  v_updated := replace(v_definition,
    'nullif(btrim(v_donor.full_name), '''')',
    'nullif(btrim(v_donor.alias), '''')');
  if v_updated = v_definition then
    raise exception 'respond_to_request public identity expression was not found';
  end if;
  execute v_updated;
end;
$migration$;

-- Submission creates a pending application but does not promote the account.
-- Staff approval is the single role-promotion point.
do $migration$
declare v_definition text; v_updated text;
begin
  select pg_catalog.pg_get_functiondef(p.oid) into v_definition
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname = 'submit_donor_application'
  limit 1;
  if v_definition is null then raise exception 'submit_donor_application function not found'; end if;
  v_updated := replace(v_definition,
    '  SET role = ''donor''::public.user_role,' || chr(10) || '      status =',
    '  SET status =');
  if v_updated = v_definition then
    raise exception 'submit_donor_application role promotion statement was not found';
  end if;
  execute v_updated;
end;
$migration$;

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
  if v_actor_id is null or not public.is_staff() then raise exception 'staff_only'; end if;
  if not exists (
    select 1 from public.donor_applications application
    where application.user_id = p_user_id
      and application.status in (
        'pending'::public.donor_application_status,
        'documents_requested'::public.donor_application_status
      )
  ) then raise exception 'donor_application_required'; end if;
  select alias into v_actor_alias from public.profiles
  where id = v_actor_id and deleted_at is null;
  if not found then raise exception 'staff_profile_unavailable'; end if;
  update public.profiles
  set role = 'donor'::public.user_role,
      status = 'verified'::public.account_status,
      blood_card_verified = true,
      updated_at = now()
  where id = p_user_id and deleted_at is null
    and role in ('user'::public.user_role, 'recipient'::public.user_role, 'donor'::public.user_role)
    and status = 'unverified'::public.account_status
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

-- Rebuild public projections using the corrected, opt-in username rule.
update public.profiles set show_real_name = show_real_name
where deleted_at is null;
