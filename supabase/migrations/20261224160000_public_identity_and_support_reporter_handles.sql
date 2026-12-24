begin;

-- Public identity is private by default. Profiles keep the user's own legal
-- name while public projections expose either that name (explicit opt-in) or
-- a stable role-scoped handle.
alter table public.profiles
  add column if not exists show_real_name boolean not null default false;

create table if not exists public.role_public_handle_counters (
  role public.user_role primary key,
  last_value bigint not null default 0 check (last_value >= 0)
);

alter table public.role_public_handle_counters enable row level security;
revoke all on table public.role_public_handle_counters from public, anon, authenticated;

-- Give every existing account a deterministic, human-readable role handle.
with ranked as (
  select
    id,
    lower(role::text) ||
      lpad(row_number() over (
        partition by role
        order by created_at, id
      )::text, 4, '0') as next_handle
  from public.profiles
)
update public.profiles p
set public_handle = ranked.next_handle
from ranked
where p.id = ranked.id;

insert into public.role_public_handle_counters (role, last_value)
select role, count(*)::bigint
from public.profiles
group by role
on conflict (role) do update
set last_value = greatest(
  public.role_public_handle_counters.last_value,
  excluded.last_value
);

create or replace function public.assign_role_public_handle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_next bigint;
begin
  if tg_op = 'UPDATE' and new.role is not distinct from old.role then
    return new;
  end if;

  insert into public.role_public_handle_counters (role, last_value)
  values (new.role, 1)
  on conflict (role) do update
    set last_value = public.role_public_handle_counters.last_value + 1
  returning last_value into v_next;

  new.public_handle :=
    pg_catalog.lower(new.role::text) || pg_catalog.lpad(v_next::text, 4, '0');
  return new;
end;
$function$;

revoke all on function public.assign_role_public_handle() from public, anon, authenticated;

drop trigger if exists profiles_assign_role_public_handle on public.profiles;
create trigger profiles_assign_role_public_handle
before insert or update of role on public.profiles
for each row execute function public.assign_role_public_handle();

-- The public donor table is intentionally minimal. Only a display label is
-- added; legal names and account metadata remain out of the public projection.
alter table public.donor_directory_public
  add column if not exists display_name text;

update public.donor_directory_public d
set display_name = case
  when p.show_real_name then coalesce(
    nullif(pg_catalog.btrim(p.full_name), ''),
    p.public_handle
  )
  else p.public_handle
end
from public.profiles p
where p.id = d.user_id;

-- Chat directory labels follow the same privacy setting. The view remains a
-- security-barrier, owner-executed projection that omits names unless opted in.
create or replace view public.chat_directory_public as
select
  p.id as user_id,
  case
    when p.show_real_name then coalesce(
      nullif(pg_catalog.btrim(p.full_name), ''),
      p.public_handle
    )
    else p.public_handle
  end as alias,
  p.role,
  case when p.share_barangay then p.barangay else null::text end as barangay,
  p.photo_path
from public.profiles p
where p.deleted_at is null
  and p.status <> 'suspended'::public.account_status
  and p.id <> auth.uid()
  and not exists (
    select 1
    from public.user_blocks b
    where b.lifted_at is null
      and (
        (b.blocker_id = auth.uid() and b.blocked_id = p.id)
        or (b.blocker_id = p.id and b.blocked_id = auth.uid())
      )
  );

-- Cache the reporter's stable username on system-feedback rows so the admin
-- inbox can identify a reporter even when their public name is enabled.
alter table public.project_feedback
  add column if not exists reporter_public_handle text;

update public.project_feedback f
set reporter_public_handle = coalesce(
  p.public_handle,
  f.reporter_alias_snapshot,
  'TABANG member'
)
from public.profiles p
where p.id = f.reporter_id
  and f.reporter_public_handle is null;

update public.project_feedback
set reporter_public_handle = coalesce(
  reporter_alias_snapshot,
  'TABANG member'
)
where reporter_public_handle is null;

alter table public.project_feedback
  alter column reporter_public_handle set default 'TABANG member',
  alter column reporter_public_handle set not null;

create or replace function public.set_project_feedback_reporter_handle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  select p.public_handle
  into new.reporter_public_handle
  from public.profiles p
  where p.id = new.reporter_id;

  new.reporter_public_handle := coalesce(
    new.reporter_public_handle,
    new.reporter_alias_snapshot,
    'TABANG member'
  );
  return new;
end;
$function$;

revoke all on function public.set_project_feedback_reporter_handle() from public, anon, authenticated;

drop trigger if exists project_feedback_reporter_handle on public.project_feedback;
create trigger project_feedback_reporter_handle
before insert or update of reporter_id on public.project_feedback
for each row execute function public.set_project_feedback_reporter_handle();

create or replace function public.set_public_identity_visibility(
  p_show_real_name boolean
)
returns setof public.profiles
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_profile public.profiles;
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  update public.profiles p
  set show_real_name = coalesce(p_show_real_name, false)
  where p.id = v_actor
    and p.deleted_at is null
    and p.status <> 'suspended'::public.account_status
  returning p.* into v_profile;

  if not found then
    raise exception 'profile_not_available';
  end if;

  return next v_profile;
end;
$function$;

revoke all on function public.set_public_identity_visibility(boolean) from public, anon;
grant execute on function public.set_public_identity_visibility(boolean) to authenticated;

-- Keep existing conversation headers aligned with the public identity
-- preference. FAQ & Needs deliberately always shows the reporter's username
-- to staff/admin, irrespective of the public-name setting.
create or replace function public.sync_chat_member_public_identity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_group_name text;
  v_handle text;
  v_show_real_name boolean;
  v_full_name text;
begin
  select t.group_name into v_group_name
  from public.chat_threads t
  where t.id = new.thread_id;

  select
    p.public_handle,
    p.show_real_name,
    nullif(pg_catalog.btrim(p.full_name), '')
  into v_handle, v_show_real_name, v_full_name
  from public.profiles p
  where p.id = new.user_id;

  if v_handle is null then
    return new;
  end if;

  if v_group_name = 'FAQ & Needs' then
    new.alias_snapshot := v_handle;
  elsif coalesce(v_show_real_name, false) then
    new.alias_snapshot := coalesce(v_full_name, v_handle);
  else
    new.alias_snapshot := v_handle;
  end if;

  return new;
end;
$function$;

revoke all on function public.sync_chat_member_public_identity() from public, anon, authenticated;

drop trigger if exists chat_thread_members_public_identity on public.chat_thread_members;
create trigger chat_thread_members_public_identity
before insert or update of alias_snapshot, user_id, thread_id
on public.chat_thread_members
for each row execute function public.sync_chat_member_public_identity();

create or replace function public.sync_public_identity_projections()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_display_name text;
begin
  v_display_name := case
    when new.show_real_name then coalesce(
      nullif(pg_catalog.btrim(new.full_name), ''),
      new.public_handle
    )
    else new.public_handle
  end;

  update public.donor_directory_public
  set display_name = v_display_name
  where user_id = new.id;

  update public.chat_thread_members m
  set alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    when new.show_real_name then coalesce(
      nullif(pg_catalog.btrim(new.full_name), ''),
      new.public_handle
    )
    else new.public_handle
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.user_id = new.id;

  -- Existing message snapshots must follow the same privacy preference.
  -- Otherwise switching back to private could leave an earlier legal name
  -- visible in a conversation history.
  update public.chat_messages m
  set sender_alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    when new.show_real_name then coalesce(
      nullif(pg_catalog.btrim(new.full_name), ''),
      new.public_handle
    )
    else new.public_handle
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.sender_id = new.id
    and m.sent_as_chapter is not true;

  return new;
end;
$function$;

revoke all on function public.sync_public_identity_projections() from public, anon, authenticated;

drop trigger if exists zz_profiles_sync_public_identity_projections on public.profiles;
create trigger zz_profiles_sync_public_identity_projections
after insert or update of show_real_name, public_handle, first_name, middle_name, last_name, role
on public.profiles
for each row execute function public.sync_public_identity_projections();

create or replace function public.sync_chat_message_public_sender_handle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_group_name text;
  v_handle text;
  v_show_real_name boolean;
  v_full_name text;
begin
  if new.sent_as_chapter then
    return new;
  end if;

  select t.group_name into v_group_name
  from public.chat_threads t
  where t.id = new.thread_id;

  select
    p.public_handle,
    p.show_real_name,
    nullif(pg_catalog.btrim(p.full_name), '')
  into v_handle, v_show_real_name, v_full_name
  from public.profiles p
  where p.id = new.sender_id;

  if v_handle is null then
    return new;
  end if;

  if v_group_name = 'FAQ & Needs' then
    new.sender_alias_snapshot := v_handle;
  elsif coalesce(v_show_real_name, false) then
    new.sender_alias_snapshot := coalesce(v_full_name, v_handle);
  else
    new.sender_alias_snapshot := v_handle;
  end if;

  return new;
end;
$function$;

revoke all on function public.sync_chat_message_public_sender_handle() from public, anon, authenticated;

drop trigger if exists chat_messages_public_sender_handle on public.chat_messages;
create trigger chat_messages_public_sender_handle
before insert on public.chat_messages
for each row execute function public.sync_chat_message_public_sender_handle();

-- Existing FAQ requests must also show the reporter's username to staff/admin.
update public.chat_thread_members m
set alias_snapshot = p.public_handle
from public.chat_threads t, public.profiles p
where m.thread_id = t.id
  and p.id = m.user_id
  and t.group_name = 'FAQ & Needs';

update public.chat_messages m
set sender_alias_snapshot = p.public_handle
from public.chat_threads t, public.profiles p
where m.thread_id = t.id
  and p.id = m.sender_id
  and t.group_name = 'FAQ & Needs';

commit;
