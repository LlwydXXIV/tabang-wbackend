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

  if v_thread_id is not null and not exists (
    select 1 from public.chat_threads t where t.id = v_thread_id
  ) then
    v_thread_id := null;
  end if;

  if v_thread_id is null then
    select t.id
      into v_thread_id
    from public.chat_threads t
    where t.legacy_id = 'STAFF-ROOM'
       or t.pair_key = 'group:staff-room'
    order by (t.legacy_id = 'STAFF-ROOM') desc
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
for all to authenticated
using (
  not private.is_staff_room_thread(id)
  or public.is_staff()
)
with check (
  not private.is_staff_room_thread(id)
  or public.is_staff()
);

drop policy if exists staff_room_members_requires_staff on public.chat_thread_members;
create policy staff_room_members_requires_staff
on public.chat_thread_members as restrictive
for all to authenticated
using (
  not private.is_staff_room_thread(thread_id)
  or public.is_staff()
)
with check (
  not private.is_staff_room_thread(thread_id)
  or public.is_staff()
);

drop policy if exists staff_room_messages_requires_staff on public.chat_messages;
create policy staff_room_messages_requires_staff
on public.chat_messages as restrictive
for all to authenticated
using (
  not private.is_staff_room_thread(thread_id)
  or public.is_staff()
)
with check (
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


-- ------------------------------------------------------- inventory writes
-- Removed units remain in a private audit ledger so administrators can review
-- and restore accidental removals without making the ledger publicly writable.
create table if not exists public.blood_unit_removals (
  id uuid primary key default gen_random_uuid(),
  barcode text not null,
  unit_snapshot jsonb not null,
  removed_by uuid references public.profiles(id) on delete set null,
  removed_at timestamptz not null default now(),
  restored_by uuid references public.profiles(id) on delete set null,
  restored_at timestamptz
);

create index if not exists blood_unit_removals_history_idx
  on public.blood_unit_removals (removed_at desc);

alter table public.blood_unit_removals enable row level security;
revoke all on public.blood_unit_removals from public, anon, authenticated;

create or replace function public.add_blood_unit(
  p_blood_type public.blood_type,
  p_component public.blood_component,
  p_storage_bay text default null,
  p_collected_on date default current_date,
  p_barcode text default null
)
returns public.blood_units
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_shelf_life integer;
  v_component_code text;
  v_barcode text;
  v_business_date date := (now() at time zone 'Asia/Manila')::date;
  v_collected date := coalesce(
    p_collected_on,
    (now() at time zone 'Asia/Manila')::date
  );
  v_unit public.blood_units;
begin
  if v_actor is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if v_collected > v_business_date or v_collected < v_business_date - 2 then
    raise exception 'invalid_collection_date';
  end if;

  v_shelf_life := case p_component
    when 'WHOLE_BLOOD'::public.blood_component then 42
    when 'PACKED_RBC'::public.blood_component then 42
    when 'PLATELETS'::public.blood_component then 5
    when 'PLASMA'::public.blood_component then 365
    else null
  end;

  if v_shelf_life is null then
    raise exception 'unsupported_blood_component';
  end if;

  v_component_code := case p_component
    when 'WHOLE_BLOOD'::public.blood_component then 'WB'
    when 'PACKED_RBC'::public.blood_component then 'RBC'
    when 'PLATELETS'::public.blood_component then 'PLT'
    when 'PLASMA'::public.blood_component then 'FFP'
    else 'UNIT'
  end;

  v_barcode := nullif(btrim(coalesce(p_barcode, '')), '');
  if v_barcode is null then
    v_barcode := v_component_code || '-' ||
      upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)) ||
      '-' || p_blood_type::text;
  end if;

  insert into public.blood_units (
    barcode, blood_type, component, storage_bay, status,
    collected_on, expires_on, created_by
  ) values (
    v_barcode,
    p_blood_type,
    p_component,
    coalesce(nullif(btrim(p_storage_bay), ''), 'Unassigned'),
    'available'::public.unit_status,
    v_collected,
    (v_collected + make_interval(days => v_shelf_life))::timestamp
      at time zone 'Asia/Manila',
    v_actor
  )
  returning * into v_unit;

  insert into public.activity_events (kind, actor_id, summary, metadata)
  values (
    'inventory'::public.activity_kind,
    v_actor,
    'Added unit ' || v_unit.barcode,
    jsonb_build_object(
      'barcode', v_unit.barcode,
      'blood_type', v_unit.blood_type,
      'component', v_unit.component
    )
  );

  return v_unit;
end;
$$;

revoke all on function public.add_blood_unit(
  public.blood_type, public.blood_component, text, date, text
) from public, anon;
grant execute on function public.add_blood_unit(
  public.blood_type, public.blood_component, text, date, text
) to authenticated;

create or replace function public.set_blood_unit_status(
  p_barcode text,
  p_status public.unit_status
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_unit public.blood_units;
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_status = 'reserved'::public.unit_status then
    raise exception 'use_reserve_unit';
  end if;

  select * into v_unit
  from public.blood_units
  where barcode = p_barcode
  for update;

  if v_unit.barcode is null then
    raise exception 'unit_not_found';
  end if;

  if v_unit.reserved_by is not null then
    raise exception 'release_reservation_first';
  end if;

  if p_status = 'available'::public.unit_status
     and v_unit.expires_on <= now() then
    raise exception 'unit_expired';
  end if;

  if p_status = 'expired'::public.unit_status
     and v_unit.expires_on > now() then
    raise exception 'unit_not_expired';
  end if;

  if p_status = 'dispatched'::public.unit_status
     and v_unit.expires_on <= now() then
    raise exception 'unit_expired';
  end if;

  update public.blood_units
  set status = p_status
  where barcode = p_barcode;

  insert into public.activity_events (kind, actor_id, summary, metadata)
  values (
    'inventory'::public.activity_kind,
    auth.uid(),
    'Changed unit ' || p_barcode || ' to ' || p_status::text,
    jsonb_build_object('barcode', p_barcode, 'status', p_status::text)
  );

  return true;
end;
$$;

revoke all on function public.set_blood_unit_status(text, public.unit_status)
  from public, anon;
grant execute on function public.set_blood_unit_status(text, public.unit_status)
  to authenticated;

create or replace function public.remove_blood_unit(p_barcode text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_unit public.blood_units;
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  select * into v_unit
  from public.blood_units
  where barcode = p_barcode
  for update;

  if v_unit.barcode is null then
    raise exception 'unit_not_found';
  end if;

  if v_unit.reserved_by is not null then
    raise exception 'release_reservation_first';
  end if;

  insert into public.blood_unit_removals (
    barcode, unit_snapshot, removed_by
  ) values (
    v_unit.barcode, to_jsonb(v_unit), auth.uid()
  );

  delete from public.blood_units
  where barcode = p_barcode;

  insert into public.activity_events (kind, actor_id, summary, metadata)
  values (
    'inventory'::public.activity_kind,
    auth.uid(),
    'Removed unit ' || p_barcode,
    jsonb_build_object('barcode', p_barcode)
  );

  return true;
end;
$$;

revoke all on function public.remove_blood_unit(text) from public, anon;
grant execute on function public.remove_blood_unit(text) to authenticated;

create or replace function public.restore_removed_blood_unit(
  p_barcode text,
  p_new_barcode text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_removal public.blood_unit_removals;
  v_barcode text := coalesce(nullif(btrim(p_new_barcode), ''), p_barcode);
  v_snapshot jsonb;
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  select * into v_removal
  from public.blood_unit_removals
  where barcode = p_barcode and restored_at is null
  order by removed_at desc
  limit 1
  for update;

  if v_removal.id is null then
    raise exception 'removed_unit_not_found';
  end if;

  if exists (select 1 from public.blood_units where barcode = v_barcode) then
    raise exception 'barcode_already_in_use';
  end if;

  v_snapshot := v_removal.unit_snapshot || jsonb_build_object(
    'barcode', v_barcode,
    'status', case
      when (v_removal.unit_snapshot->>'expires_on')::timestamptz <= now()
        then 'expired'
      else 'available'
    end,
    'reserved_by', null,
    'reservation_note', null,
    'reserved_at', null,
    'row_version', coalesce((v_removal.unit_snapshot->>'row_version')::bigint, 1) + 1,
    'updated_at', now()
  );

  insert into public.blood_units
  select (jsonb_populate_record(null::public.blood_units, v_snapshot)).*;

  update public.blood_unit_removals
  set restored_by = auth.uid(),
      restored_at = now()
  where id = v_removal.id;

  insert into public.activity_events (kind, actor_id, summary, metadata)
  values (
    'inventory'::public.activity_kind,
    auth.uid(),
    'Restored unit ' || v_barcode,
    jsonb_build_object('barcode', v_barcode, 'removal_id', v_removal.id)
  );

  return true;
end;
$$;

revoke all on function public.restore_removed_blood_unit(text, text)
  from public, anon;
grant execute on function public.restore_removed_blood_unit(text, text)
  to authenticated;

create or replace function public.list_removed_blood_units()
returns table (
  barcode text,
  unit_snapshot jsonb,
  removed_by uuid,
  removed_at timestamptz,
  restored_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  return query
  select r.barcode, r.unit_snapshot, r.removed_by, r.removed_at, r.restored_at
  from public.blood_unit_removals r
  order by r.removed_at desc;
end;
$$;

revoke all on function public.list_removed_blood_units() from public, anon;
grant execute on function public.list_removed_blood_units() to authenticated;

-- The warning RPC is also guarded against self-warning and staff-to-staff
-- moderation. UI restrictions are not a substitute for these database checks.
create or replace function public.warn_user(
  p_user_id uuid,
  p_reason text
)
returns public.account_warnings
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  p public.profiles;
  w public.account_warnings;
  next_level smallint;
begin
  if not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_user_id = auth.uid() then
    raise exception 'cannot_warn_self';
  end if;

  select * into p
  from public.profiles
  where id = p_user_id and deleted_at is null
  for update;

  if p.id is null then
    raise exception 'user_not_found';
  end if;

  if p.role in ('staff'::public.user_role, 'admin'::public.user_role)
     and not public.is_admin() then
    raise exception 'admin_required';
  end if;

  if p.status = 'suspended'::public.account_status then
    raise exception 'already_suspended';
  end if;

  next_level := least(3, p.warning_count + 1)::smallint;

  insert into public.account_warnings (
    user_id, level, message, issued_by, issued_by_alias_snapshot
  ) values (
    p_user_id,
    next_level,
    coalesce(
      nullif(btrim(p_reason), ''),
      'A chapter moderator flagged activity on your account.'
    ),
    auth.uid(),
    (select alias from public.profiles where id = auth.uid())
  )
  returning * into w;

  update public.profiles
  set warning_count = next_level,
      status = case
        when next_level >= 3 then 'suspended'::public.account_status
        else 'warned'::public.account_status
      end,
      suspension_reason = case
        when next_level >= 3 then 'Three moderation warnings on record.'
        else null
      end,
      updated_at = now()
  where id = p_user_id;

  insert into public.activity_events (kind, actor_id, subject_id, summary, metadata)
  values (
    'warning'::public.activity_kind,
    auth.uid(),
    p_user_id,
    'Issued warning ' || next_level || ' to ' || p.alias,
    jsonb_build_object('warning_id', w.id, 'level', next_level)
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    p_user_id,
    'warning',
    'Account warning',
    coalesce(nullif(btrim(p_reason), ''), 'Please review the community rules.'),
    'account_warnings',
    w.id
  );

  perform public.refresh_donor_directory(p_user_id);
  return w;
end;
$$;


-- ------------------------------------------------------ donor applications
create or replace function public.decide_donor_application(
  p_application_id uuid,
  p_status public.donor_application_status,
  p_note text default null,
  p_requested_documents text[] default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_application public.donor_applications;
  v_actor_alias text;
  v_subject_alias text;
  v_documents text[];
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_status not in (
    'documents_requested'::public.donor_application_status,
    'verified'::public.donor_application_status,
    'rejected'::public.donor_application_status
  ) then
    raise exception 'invalid_application_decision';
  end if;

  if length(coalesce(p_note, '')) > 1000 then
    raise exception 'application_note_too_long';
  end if;

  select * into v_application
  from public.donor_applications
  where id = p_application_id
  for update;

  if v_application.id is null then
    raise exception 'application_not_found';
  end if;

  if v_application.status not in (
    'pending'::public.donor_application_status,
    'documents_requested'::public.donor_application_status
  ) then
    raise exception 'application_already_decided';
  end if;

  select alias into v_actor_alias
  from public.profiles
  where id = auth.uid() and deleted_at is null;

  select alias into v_subject_alias
  from public.profiles
  where id = v_application.user_id and deleted_at is null;

  if v_subject_alias is null then
    raise exception 'applicant_profile_not_found';
  end if;

  v_documents := coalesce(
    p_requested_documents,
    v_application.requested_documents
  );

  if p_status = 'documents_requested'::public.donor_application_status
     and coalesce(cardinality(v_documents), 0) = 0 then
    raise exception 'requested_documents_required';
  end if;

  if p_status = 'verified'::public.donor_application_status then
    if not public.verify_donor_card(v_application.user_id) then
      raise exception 'donor_card_verification_failed';
    end if;
  elsif p_status = 'rejected'::public.donor_application_status then
    update public.profiles
    set status = 'unverified'::public.account_status,
        blood_card_verified = false,
        updated_at = now()
    where id = v_application.user_id;
  end if;

  update public.donor_applications
  set status = p_status,
      staff_note = nullif(btrim(coalesce(p_note, '')), ''),
      requested_documents = v_documents,
      decided_by = auth.uid(),
      decided_at = now(),
      updated_at = now()
  where id = p_application_id;

  insert into public.activity_events (
    kind, actor_id, subject_id,
    actor_alias_snapshot, subject_alias_snapshot,
    summary, metadata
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
    jsonb_build_object(
      'application_id', p_application_id,
      'status', p_status::text,
      'requested_documents', v_documents
    )
  );

  return true;
end;
$$;

revoke all on function public.decide_donor_application(
  uuid, public.donor_application_status, text, text[]
) from public, anon;
grant execute on function public.decide_donor_application(
  uuid, public.donor_application_status, text, text[]
) to authenticated;

-- --------------------------------------------------------- donor controls
create or replace function public.set_donor_components(
  p_user_id uuid,
  p_components public.blood_component[]
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_profile public.profiles;
  v_allowed public.blood_component[];
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if coalesce(cardinality(p_components), 0) = 0 then
    raise exception 'at_least_one_component_required';
  end if;

  select * into v_profile
  from public.profiles
  where id = p_user_id and deleted_at is null
  for update;

  if v_profile.id is null or v_profile.role <> 'donor'::public.user_role then
    raise exception 'donor_not_found';
  end if;

  if v_profile.role in ('staff'::public.user_role, 'admin'::public.user_role)
     and not public.is_admin() then
    raise exception 'admin_required';
  end if;

  select case
    when cardinality(p_components) >= cardinality(
      enum_range(null::public.blood_component)
    ) then null::public.blood_component[]
    else p_components
  end into v_allowed;

  update public.profiles
  set allowed_components = v_allowed,
      updated_at = now()
  where id = p_user_id;

  insert into public.activity_events (
    kind, actor_id, subject_id,
    actor_alias_snapshot, subject_alias_snapshot,
    summary, metadata
  ) values (
    'profile'::public.activity_kind,
    auth.uid(),
    p_user_id,
    (select alias from public.profiles where id = auth.uid()),
    v_profile.alias,
    'Updated allowed donation components for ' || v_profile.alias,
    jsonb_build_object(
      'allowed_components',
      coalesce(to_jsonb(v_allowed), 'null'::jsonb)
    )
  );

  perform public.refresh_donor_directory(p_user_id);
  return true;
end;
$$;

revoke all on function public.set_donor_components(
  uuid, public.blood_component[]
) from public, anon;
grant execute on function public.set_donor_components(
  uuid, public.blood_component[]
) to authenticated;

create or replace function public.update_donation_window(
  p_user_id uuid,
  p_last_donation_date date,
  p_component public.blood_component
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_profile public.profiles;
  v_actor_alias text;
  v_business_date date := (now() at time zone 'Asia/Manila')::date;
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_last_donation_date is null
     or p_last_donation_date > v_business_date
     or p_component is null then
    raise exception 'invalid_donation_window';
  end if;

  select * into v_profile
  from public.profiles
  where id = p_user_id and deleted_at is null
  for update;

  if v_profile.id is null or v_profile.role <> 'donor'::public.user_role then
    raise exception 'donor_not_found';
  end if;

  select alias into v_actor_alias
  from public.profiles
  where id = auth.uid();

  update public.profiles
  set last_donation_date = p_last_donation_date,
      last_donation_component = p_component,
      updated_at = now()
  where id = p_user_id;

  insert into public.activity_events (
    kind, actor_id, subject_id,
    actor_alias_snapshot, subject_alias_snapshot,
    summary, metadata
  ) values (
    'profile'::public.activity_kind,
    auth.uid(),
    p_user_id,
    coalesce(v_actor_alias, ''),
    v_profile.alias,
    'Corrected donor cooldown window for ' || v_profile.alias,
    jsonb_build_object(
      'last_donation_date', p_last_donation_date,
      'last_donation_component', p_component::text
    )
  );

  perform public.refresh_donor_directory(p_user_id);
  return true;
end;
$$;

revoke all on function public.update_donation_window(
  uuid, date, public.blood_component
) from public, anon;
grant execute on function public.update_donation_window(
  uuid, date, public.blood_component
) to authenticated;

-- Keep the displayed cooldown anchor on the Philippine calendar date even
-- when the database server session is configured for UTC.
create or replace function public.trg_apply_donation()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.profiles
  set total_donations = total_donations + 1,
      last_donation_date = (new.donated_at at time zone 'Asia/Manila')::date,
      last_donation_component = new.component,
      updated_at = now()
  where id = new.donor_id;

  perform public.refresh_donor_directory(new.donor_id);
  return new;
end;
$$;

create or replace function public.record_donation(
  p_donor_id uuid,
  p_component public.blood_component,
  p_notes text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_profile public.profiles;
  v_actor_alias text;
begin
  if auth.uid() is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  if p_component is null or length(coalesce(p_notes, '')) > 1000 then
    raise exception 'invalid_donation_record';
  end if;

  select * into v_profile
  from public.profiles
  where id = p_donor_id and deleted_at is null
  for update;

  if v_profile.id is null
     or v_profile.role <> 'donor'::public.user_role
     or v_profile.status = 'suspended'::public.account_status
     or not v_profile.blood_card_verified then
    raise exception 'donor_not_eligible_for_recording';
  end if;

  if v_profile.allowed_components is not null
     and not (p_component = any(v_profile.allowed_components)) then
    raise exception 'component_not_allowed_for_donor';
  end if;

  select alias into v_actor_alias
  from public.profiles
  where id = auth.uid();

  insert into public.donations (
    donor_id, component, donated_at, recorded_by, notes
  ) values (
    p_donor_id,
    p_component,
    now(),
    auth.uid(),
    nullif(btrim(coalesce(p_notes, '')), '')
  );

  insert into public.activity_events (
    kind, actor_id, subject_id,
    actor_alias_snapshot, subject_alias_snapshot,
    summary, metadata
  ) values (
    'donation'::public.activity_kind,
    auth.uid(),
    p_donor_id,
    coalesce(v_actor_alias, ''),
    v_profile.alias,
    'Recorded a ' || replace(lower(p_component::text), '_', ' ')
      || ' donation for ' || v_profile.alias,
    jsonb_build_object('component', p_component::text)
  );

  return true;
end;
$$;

revoke all on function public.record_donation(
  uuid, public.blood_component, text
) from public, anon;
grant execute on function public.record_donation(
  uuid, public.blood_component, text
) to authenticated;

revoke all on function public.warn_user(uuid, text)
  from public, anon;
grant execute on function public.warn_user(uuid, text)
  to authenticated;
