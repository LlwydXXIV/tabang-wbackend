-- Secure chat reads and writes for authenticated thread members.
-- This migration does not seed or modify application data.

create or replace function public.is_chat_thread_member(p_thread_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.chat_thread_members m
    where m.thread_id = p_thread_id
      and m.user_id = auth.uid()
  );
$$;

revoke all on function public.is_chat_thread_member(uuid) from public, anon;
grant execute on function public.is_chat_thread_member(uuid) to authenticated;

-- A member may see the other membership rows belonging to their own thread.
-- They still cannot enumerate membership in unrelated threads.
drop policy if exists chat_thread_members_select on public.chat_thread_members;
create policy chat_thread_members_select
on public.chat_thread_members
for select
using (
  user_id = auth.uid()
  or public.is_staff()
  or public.is_chat_thread_member(thread_id)
);

drop policy if exists chat_threads_select on public.chat_threads;
create policy chat_threads_select
on public.chat_threads
for select
using (public.is_staff() or public.is_chat_thread_member(id));

drop policy if exists chat_messages_select on public.chat_messages;
create policy chat_messages_select
on public.chat_messages
for select
using (public.is_staff() or public.is_chat_thread_member(thread_id));

create or replace function public.send_message(
  p_thread_id uuid,
  p_text text,
  p_as_chapter boolean default false
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_sender uuid;
  v_alias text;
  v_chapter_id uuid;
  v_chapter_name text;
  v_message_id uuid;
  v_kind public.thread_kind;
  v_muted boolean;
  v_other uuid;
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  if p_text is null or length(btrim(p_text)) not between 1 and 4000 then
    raise exception 'invalid_message';
  end if;

  if not public.is_chat_thread_member(p_thread_id) then
    raise exception 'not_thread_member';
  end if;

  select t.kind, t.is_muted
    into v_kind, v_muted
  from public.chat_threads t
  where t.id = p_thread_id
  for update;

  if not found then
    raise exception 'thread_not_found';
  end if;
  if v_muted then
    raise exception 'thread_muted';
  end if;

  if v_kind = 'direct' then
    select m.user_id into v_other
    from public.chat_thread_members m
    where m.thread_id = p_thread_id
      and m.user_id <> v_actor
    limit 1;

    if v_other is not null and exists (
      select 1 from public.user_blocks b
      where b.lifted_at is null
        and ((b.blocker_id = v_actor and b.blocked_id = v_other)
          or (b.blocker_id = v_other and b.blocked_id = v_actor))
    ) then
      raise exception 'messaging_blocked';
    end if;
  end if;

  if p_as_chapter then
    if not public.is_staff() then
      raise exception 'chapter_identity_not_permitted';
    end if;

    select cs.chapter_account_id, cs.chapter_name
      into v_chapter_id, v_chapter_name
    from public.chapter_settings cs
    where cs.id = 1;

    if v_chapter_id is null then
      raise exception 'chapter_account_not_configured';
    end if;

    v_sender := v_chapter_id;
    v_alias := v_chapter_name;
  else
    v_sender := v_actor;
    select p.alias into v_alias
    from public.profiles p
    where p.id = v_actor;
  end if;

  insert into public.chat_messages (
    thread_id, sender_id, sender_alias_snapshot, text, sent_as_chapter
  ) values (
    p_thread_id, v_sender, coalesce(v_alias, 'TABANG'), btrim(p_text), p_as_chapter
  )
  returning id into v_message_id;

  update public.chat_thread_members
  set last_read_at = now()
  where thread_id = p_thread_id and user_id = v_actor;

  update public.chat_threads
  set updated_at = now()
  where id = p_thread_id;

  return v_message_id;
end;
$$;

revoke all on function public.send_message(uuid, text, boolean) from public, anon;
grant execute on function public.send_message(uuid, text, boolean) to authenticated;

create or replace function public.get_or_create_thread(
  p_other_user_id uuid,
  p_first_message text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_pair_key text;
  v_thread_id uuid;
  v_actor_alias text;
  v_other_alias text;
  v_first text := nullif(btrim(p_first_message), '');
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;
  if p_other_user_id is null or p_other_user_id = v_actor then
    raise exception 'invalid_participant';
  end if;

  select p.alias into v_actor_alias
  from public.profiles p
  where p.id = v_actor and p.deleted_at is null;
  if not found then
    raise exception 'profile_not_found';
  end if;

  select p.alias into v_other_alias
  from public.profiles p
  where p.id = p_other_user_id and p.deleted_at is null;
  if not found then
    raise exception 'other_profile_not_found';
  end if;

  if exists (
    select 1 from public.user_blocks b
    where b.lifted_at is null
      and ((b.blocker_id = v_actor and b.blocked_id = p_other_user_id)
        or (b.blocker_id = p_other_user_id and b.blocked_id = v_actor))
  ) then
    raise exception 'messaging_blocked';
  end if;

  v_pair_key := least(v_actor::text, p_other_user_id::text)
    || ':' || greatest(v_actor::text, p_other_user_id::text);

  insert into public.chat_threads (pair_key, kind)
  values (v_pair_key, 'direct')
  on conflict (pair_key) do update
    set updated_at = public.chat_threads.updated_at
  returning id into v_thread_id;

  insert into public.chat_thread_members (thread_id, user_id, alias_snapshot)
  values
    (v_thread_id, v_actor, v_actor_alias),
    (v_thread_id, p_other_user_id, v_other_alias)
  on conflict (thread_id, user_id) do nothing;

  if v_first is not null then
    perform public.send_message(v_thread_id, v_first, false);
  end if;

  return v_thread_id;
end;
$$;

revoke all on function public.get_or_create_thread(uuid, text) from public, anon;
grant execute on function public.get_or_create_thread(uuid, text) to authenticated;
