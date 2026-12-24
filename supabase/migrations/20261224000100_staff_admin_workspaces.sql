-- Staff/admin communication and administrator-only project feedback.
-- Community chat reports remain in public.user_reports and are not mixed with
-- these project-level submissions.

-- ------------------------------------------------------------- staff room
create or replace function public.ensure_staff_room()
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_thread_id uuid;
begin
  if v_actor is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  -- Reuse the configured room first, then the documented legacy room id.
  select cs.staff_room_thread_id
    into v_thread_id
  from public.chapter_settings cs
  where cs.id = 1;

  if v_thread_id is null then
    select t.id
      into v_thread_id
    from public.chat_threads t
    where t.legacy_id = 'STAFF-ROOM'
    limit 1;
  end if;

  if v_thread_id is null then
    insert into public.chat_threads (
      legacy_id, pair_key, kind, group_name
    ) values (
      'STAFF-ROOM', 'group:staff-room', 'group'::public.thread_kind,
      'Staff & Admin'
    )
    on conflict (legacy_id) do update
      set kind = 'group'::public.thread_kind,
          group_name = 'Staff & Admin',
          updated_at = now()
    returning id into v_thread_id;
  else
    update public.chat_threads
    set legacy_id = 'STAFF-ROOM',
        pair_key = 'group:staff-room',
        kind = 'group'::public.thread_kind,
        group_name = 'Staff & Admin',
        updated_at = now()
    where id = v_thread_id;
  end if;

  update public.chapter_settings
  set staff_room_thread_id = v_thread_id,
      updated_at = now()
  where id = 1;

  -- Reconcile membership every time the room is opened. Demoted, suspended,
  -- and deleted accounts lose membership; all active staff/admin accounts
  -- are added without needing a community/chapter account.
  delete from public.chat_thread_members m
  where m.thread_id = v_thread_id
    and not exists (
      select 1
      from public.profiles p
      where p.id = m.user_id
        and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
        and p.status <> 'suspended'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (
    thread_id, user_id, alias_snapshot
  )
  select v_thread_id, p.id, p.alias
  from public.profiles p
  where p.role in ('staff'::public.user_role, 'admin'::public.user_role)
    and p.status <> 'suspended'::public.account_status
    and p.deleted_at is null
  on conflict (thread_id, user_id) do update
    set alias_snapshot = excluded.alias_snapshot;

  return v_thread_id;
end;
$$;

revoke all on function public.ensure_staff_room() from public, anon;
grant execute on function public.ensure_staff_room() to authenticated;

create or replace function public.sync_staff_room_membership()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_thread_id uuid;
begin
  select id into v_thread_id
  from public.chat_threads
  where legacy_id = 'STAFF-ROOM'
  limit 1;

  if v_thread_id is null then
    return new;
  end if;

  if new.role in ('staff'::public.user_role, 'admin'::public.user_role)
     and new.status <> 'suspended'::public.account_status
     and new.deleted_at is null then
    insert into public.chat_thread_members (
      thread_id, user_id, alias_snapshot
    ) values (v_thread_id, new.id, new.alias)
    on conflict (thread_id, user_id) do update
      set alias_snapshot = excluded.alias_snapshot;
  else
    delete from public.chat_thread_members
    where thread_id = v_thread_id and user_id = new.id;
  end if;

  return new;
end;
$$;

revoke all on function public.sync_staff_room_membership()
  from public, anon, authenticated;

drop trigger if exists sync_staff_room_membership on public.profiles;
create trigger sync_staff_room_membership
after insert or update of role, status, deleted_at, alias
on public.profiles
for each row execute function public.sync_staff_room_membership();

-- These restrictive policies prevent stale membership rows from granting
-- access to the internal room after an account is demoted or suspended.
-- Keep the policy helper outside PostgREST's exposed public schema.
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create or replace function private.is_staff_room_thread(p_thread_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.chat_threads t
    where t.id = p_thread_id
      and t.legacy_id = 'STAFF-ROOM'
  );
$$;

revoke all on function private.is_staff_room_thread(uuid)
  from public, anon;
grant execute on function private.is_staff_room_thread(uuid)
  to authenticated;

drop policy if exists staff_room_requires_staff on public.chat_threads;
create policy staff_room_requires_staff
on public.chat_threads as restrictive
for select to authenticated
using (
  not private.is_staff_room_thread(id)
  or public.is_staff()
);

drop policy if exists staff_room_members_requires_staff on public.chat_thread_members;
create policy staff_room_members_requires_staff
on public.chat_thread_members as restrictive
for select to authenticated
using (
  not private.is_staff_room_thread(thread_id)
  or public.is_staff()
);

drop policy if exists staff_room_messages_requires_staff on public.chat_messages;
create policy staff_room_messages_requires_staff
on public.chat_messages as restrictive
for select to authenticated
using (
  not private.is_staff_room_thread(thread_id)
  or public.is_staff()
);

-- ------------------------------------------------------- project feedback
create table if not exists public.project_feedback (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reporter_alias_snapshot text not null default '',
  category text not null check (category in (
    'System issue',
    'Data correction',
    'Feedback or suggestion',
    'Report a problem'
  )),
  message text not null check (length(btrim(message)) between 5 and 3900),
  status text not null default 'open'
    check (status in ('open', 'reviewing', 'resolved', 'dismissed')),
  admin_note text,
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists project_feedback_status_created_idx
  on public.project_feedback (status, created_at desc);

alter table public.project_feedback enable row level security;
revoke all on public.project_feedback from public, anon, authenticated;
grant select on public.project_feedback to authenticated;

drop policy if exists project_feedback_admin_read on public.project_feedback;
create policy project_feedback_admin_read
on public.project_feedback
for select to authenticated
using (public.is_admin());

create or replace function public.submit_project_feedback(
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
  v_feedback_id uuid;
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

  insert into public.project_feedback (
    reporter_id, reporter_alias_snapshot, category, message
  ) values (
    v_actor, coalesce(v_alias, 'TABANG member'), p_category, v_message
  )
  returning id into v_feedback_id;

  return v_feedback_id;
end;
$$;

revoke all on function public.submit_project_feedback(text, text)
  from public, anon;
grant execute on function public.submit_project_feedback(text, text)
  to authenticated;

create or replace function public.update_project_feedback(
  p_feedback_id uuid,
  p_status text,
  p_admin_note text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_admin() then
    raise exception 'admin_only';
  end if;

  if p_status is null or p_status not in (
    'open', 'reviewing', 'resolved', 'dismissed'
  ) then
    raise exception 'invalid_feedback_status';
  end if;

  update public.project_feedback
  set status = p_status,
      admin_note = nullif(btrim(coalesce(p_admin_note, '')), ''),
      reviewed_by = case when p_status = 'open' then null else auth.uid() end,
      reviewed_at = case when p_status = 'open' then null else now() end,
      updated_at = now()
  where id = p_feedback_id;

  if not found then
    raise exception 'feedback_not_found';
  end if;

  return true;
end;
$$;

revoke all on function public.update_project_feedback(uuid, text, text)
  from public, anon;
grant execute on function public.update_project_feedback(uuid, text, text)
  to authenticated;

-- ------------------------------------------------------------- moderation
create or replace function public.set_chat_message_flag(
  p_message_id uuid,
  p_flag public.moderation_flag,
  p_reason text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_staff() then
    raise exception 'staff_only';
  end if;

  update public.chat_messages
  set flag = p_flag,
      flag_reason = case
        when p_flag = 'clean'::public.moderation_flag then null
        else nullif(btrim(coalesce(p_reason, '')), '')
      end
  where id = p_message_id and deleted_at is null;

  if not found then
    raise exception 'message_not_found';
  end if;

  return true;
end;
$$;

revoke all on function public.set_chat_message_flag(uuid, public.moderation_flag, text)
  from public, anon;
grant execute on function public.set_chat_message_flag(uuid, public.moderation_flag, text)
  to authenticated;

create or replace function public.set_chat_thread_muted(
  p_thread_id uuid,
  p_muted boolean
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_staff() then
    raise exception 'staff_only';
  end if;

  update public.chat_threads
  set is_muted = coalesce(p_muted, false),
      updated_at = now()
  where id = p_thread_id
    and (legacy_id is distinct from 'STAFF-ROOM' or public.is_staff());

  if not found then
    raise exception 'thread_not_found';
  end if;

  return true;
end;
$$;

revoke all on function public.set_chat_thread_muted(uuid, boolean)
  from public, anon;
grant execute on function public.set_chat_thread_muted(uuid, boolean)
  to authenticated;

create or replace function public.resolve_user_report(
  p_report_id uuid,
  p_status public.report_status
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_status not in (
    'open'::public.report_status,
    'resolved'::public.report_status,
    'dismissed'::public.report_status
  ) then
    raise exception 'invalid_report_status';
  end if;

  update public.user_reports
  set status = p_status,
      resolved_by = case
        when p_status = 'open'::public.report_status then null
        else auth.uid()
      end,
      resolved_at = case
        when p_status = 'open'::public.report_status then null
        else now()
      end
  where id = p_report_id;

  if not found then
    raise exception 'report_not_found';
  end if;

  return true;
end;
$$;

revoke all on function public.resolve_user_report(uuid, public.report_status)
  from public, anon;
grant execute on function public.resolve_user_report(uuid, public.report_status)
  to authenticated;

create or replace function public.set_account_status(
  p_user_id uuid,
  p_status public.account_status,
  p_reason text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_target public.profiles;
  v_next_status public.account_status;
begin
  if not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_user_id = auth.uid() then
    raise exception 'cannot_change_own_status';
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
      and v_target.role = 'donor'
      and not v_target.blood_card_verified
      then 'unverified'::public.account_status
    else p_status
  end;

  update public.profiles
  set status = v_next_status,
      suspension_reason = case
        when v_next_status = 'suspended'::public.account_status
          then nullif(btrim(coalesce(p_reason, '')), '')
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

  insert into public.activity_events (
    kind, actor_id, subject_id, summary, metadata
  ) values (
    'suspension'::public.activity_kind,
    auth.uid(),
    p_user_id,
    case
      when v_next_status = 'suspended'::public.account_status
        then 'Suspended ' || v_target.alias
      else 'Reinstated ' || v_target.alias
    end,
    jsonb_build_object('reason', nullif(btrim(coalesce(p_reason, '')), ''))
  );

  perform public.refresh_donor_directory(p_user_id);

  return true;
end;
$$;

revoke all on function public.set_account_status(uuid, public.account_status, text)
  from public, anon;
grant execute on function public.set_account_status(uuid, public.account_status, text)
  to authenticated;
