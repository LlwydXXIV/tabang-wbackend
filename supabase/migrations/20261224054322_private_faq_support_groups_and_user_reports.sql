-- Route FAQ & Needs through one private group per community reporter.
-- Every active, verified staff/admin account is a member; ordinary community
-- accounts still cannot initiate general direct messages to staff.
create or replace function public.submit_chapter_feedback(
  p_category text,
  p_message text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_alias text;
  v_message text := nullif(btrim(p_message), '');
  v_pair_key text;
  v_thread_id uuid;
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  if p_category is null or p_category not in (
    'System issue',
    'Data correction',
    'Feedback or suggestion',
    'Report a problem'
  ) then
    raise exception 'invalid_feedback_category';
  end if;

  if v_message is null or length(v_message) < 5 or length(v_message) > 3900 then
    raise exception 'invalid_feedback_message';
  end if;

  select p.alias into v_alias
  from public.profiles p
  where p.id = v_actor
    and p.deleted_at is null
    and p.status <> 'suspended'::public.account_status;

  if not found then
    raise exception 'profile_not_available';
  end if;

  if not exists (
    select 1
    from public.profiles p
    where p.role in ('staff'::public.user_role, 'admin'::public.user_role)
      and p.status = 'verified'::public.account_status
      and p.deleted_at is null
  ) then
    raise exception 'support_not_available';
  end if;

  -- The reporter-specific key prevents one community member from seeing
  -- another member's support conversation.
  v_pair_key := 'group:faq-needs:' || v_actor::text;

  insert into public.chat_threads (pair_key, kind, group_name)
  values (
    v_pair_key,
    'group'::public.thread_kind,
    'FAQ & Needs'
  )
  on conflict (pair_key) do update
    set kind = 'group'::public.thread_kind,
        group_name = 'FAQ & Needs',
        updated_at = public.chat_threads.updated_at
  returning id into v_thread_id;

  -- Retain the reporter and active staff/admin members only.
  delete from public.chat_thread_members m
  where m.thread_id = v_thread_id
    and m.user_id <> v_actor
    and not exists (
      select 1
      from public.profiles p
      where p.id = m.user_id
        and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
        and p.status = 'verified'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (
    thread_id, user_id, alias_snapshot
  )
  select
    v_thread_id,
    p.id,
    coalesce(p.alias, 'TABANG member')
  from public.profiles p
  where p.id = v_actor
     or (
       p.role in ('staff'::public.user_role, 'admin'::public.user_role)
       and p.status = 'verified'::public.account_status
       and p.deleted_at is null
     )
  on conflict (thread_id, user_id) do update
    set alias_snapshot = excluded.alias_snapshot;

  -- Store the category in the opening message so staff can triage it without
  -- exposing the report to the public community workspace.
  perform public.send_message(
    v_thread_id,
    '[' || p_category || '] ' || v_message,
    false
  );

  return v_thread_id;
end;
$$;

revoke all on function public.submit_chapter_feedback(text, text)
  from public, anon;
grant execute on function public.submit_chapter_feedback(text, text)
  to authenticated;

-- Reconcile all FAQ & Needs memberships whenever a staff member opens the
-- internal Messages workspace. This also gives newly verified staff access to
-- existing support threads and removes demoted/deleted staff memberships.
create or replace function public.sync_staff_support_memberships()
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_changed integer := 0;
begin
  if v_actor is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  delete from public.chat_thread_members m
  using public.chat_threads t
  where t.id = m.thread_id
    and t.kind = 'group'::public.thread_kind
    and t.group_name = 'FAQ & Needs'
    and m.user_id::text <> split_part(t.pair_key, ':', 3)
    and not exists (
      select 1
      from public.profiles p
      where p.id = m.user_id
        and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
        and p.status = 'verified'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (
    thread_id, user_id, alias_snapshot
  )
  select
    t.id,
    p.id,
    coalesce(p.alias, 'TABANG member')
  from public.chat_threads t
  cross join public.profiles p
  where t.kind = 'group'::public.thread_kind
    and t.group_name = 'FAQ & Needs'
    and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
    and p.status = 'verified'::public.account_status
    and p.deleted_at is null
  on conflict (thread_id, user_id) do update
    set alias_snapshot = excluded.alias_snapshot;

  get diagnostics v_changed = row_count;
  return v_changed;
end;
$$;

revoke all on function public.sync_staff_support_memberships()
  from public, anon;
grant execute on function public.sync_staff_support_memberships()
  to authenticated;

-- Community users may report only the other participant in a direct
-- conversation. Staff/admin can also flag an account from User management
-- without fabricating a conversation; auth.uid() remains the reporter.
create or replace function public.submit_user_report(
  p_reported_user_id uuid,
  p_reason text,
  p_details text default null,
  p_thread_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_actor_status public.account_status;
  v_target_status public.account_status;
  v_target_role public.user_role;
  v_details text := nullif(btrim(p_details), '');
  v_thread_kind public.thread_kind;
  v_report_id uuid;
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  if p_reported_user_id is null or p_reported_user_id = v_actor then
    raise exception 'invalid_report_target';
  end if;

  if p_reason is null or p_reason not in (
    'Paid blood solicitation',
    'Spam or scam',
    'Harassment or bullying',
    'Fake donor or recipient profile',
    'Other'
  ) then
    raise exception 'invalid_report_reason';
  end if;

  if v_details is not null and length(v_details) > 2000 then
    raise exception 'invalid_report_details';
  end if;

  select p.status
    into v_actor_status
  from public.profiles p
  where p.id = v_actor
    and p.deleted_at is null;

  if not found or v_actor_status = 'suspended'::public.account_status then
    raise exception 'reporter_not_available';
  end if;

  select p.status, p.role
    into v_target_status, v_target_role
  from public.profiles p
  where p.id = p_reported_user_id
    and p.deleted_at is null;

  if not found then
    raise exception 'reported_user_not_found';
  end if;

  if v_target_role in ('staff'::public.user_role, 'admin'::public.user_role)
     and not public.is_admin() then
    raise exception 'admin_required_to_flag_staff';
  end if;

  if p_thread_id is not null then
    select t.kind
      into v_thread_kind
    from public.chat_threads t
    where t.id = p_thread_id;

    if not found or v_thread_kind <> 'direct'::public.thread_kind then
      raise exception 'invalid_report_thread';
    end if;

    if not exists (
      select 1 from public.chat_thread_members m
      where m.thread_id = p_thread_id and m.user_id = v_actor
    ) or not exists (
      select 1 from public.chat_thread_members m
      where m.thread_id = p_thread_id and m.user_id = p_reported_user_id
    ) then
      raise exception 'report_thread_membership_required';
    end if;
  elsif not public.is_staff() then
    raise exception 'report_thread_required';
  end if;

  insert into public.user_reports (
    reporter_id,
    reported_user_id,
    reason,
    details,
    thread_id
  ) values (
    v_actor,
    p_reported_user_id,
    p_reason,
    v_details,
    p_thread_id
  )
  returning id into v_report_id;

  return v_report_id;
end;
$$;

revoke all on function public.submit_user_report(uuid, text, text, uuid)
  from public, anon;
grant execute on function public.submit_user_report(uuid, text, text, uuid)
  to authenticated;
