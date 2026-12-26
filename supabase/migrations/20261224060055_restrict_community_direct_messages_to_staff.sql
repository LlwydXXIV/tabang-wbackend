-- Community accounts may contact staff/admin only through their private
-- FAQ & Needs support group. A hidden picker is not an authorization boundary:
-- enforce the rule in both the thread-creation and message RPCs, and restrict
-- old mixed direct threads to their staff/admin participant(s).

create or replace function private.is_community_staff_direct_thread(
  p_thread_id uuid
)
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
      and t.kind = 'direct'::public.thread_kind
      and (
        select count(*)
        from public.chat_thread_members m
        where m.thread_id = t.id
      ) >= 2
      and exists (
        select 1
        from public.chat_thread_members m
        join public.profiles p on p.id = m.user_id
        where m.thread_id = t.id
          and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
      )
      and exists (
        select 1
        from public.chat_thread_members m
        join public.profiles p on p.id = m.user_id
        where m.thread_id = t.id
          and p.role not in ('staff'::public.user_role, 'admin'::public.user_role)
      )
  );
$$;

revoke all on function private.is_community_staff_direct_thread(uuid)
  from public, anon;
grant execute on function private.is_community_staff_direct_thread(uuid)
  to authenticated;

drop policy if exists community_staff_direct_threads_are_support_only
  on public.chat_threads;
create policy community_staff_direct_threads_are_support_only
on public.chat_threads as restrictive
for all to authenticated
using (
  not private.is_community_staff_direct_thread(id)
  or (public.is_staff() and public.is_chat_thread_member(id))
)
with check (
  not private.is_community_staff_direct_thread(id)
  or (public.is_staff() and public.is_chat_thread_member(id))
);

drop policy if exists community_staff_direct_members_are_support_only
  on public.chat_thread_members;
create policy community_staff_direct_members_are_support_only
on public.chat_thread_members as restrictive
for all to authenticated
using (
  not private.is_community_staff_direct_thread(thread_id)
  or (public.is_staff() and public.is_chat_thread_member(thread_id))
)
with check (
  not private.is_community_staff_direct_thread(thread_id)
  or (public.is_staff() and public.is_chat_thread_member(thread_id))
);

drop policy if exists community_staff_direct_messages_are_support_only
  on public.chat_messages;
create policy community_staff_direct_messages_are_support_only
on public.chat_messages as restrictive
for all to authenticated
using (
  not private.is_community_staff_direct_thread(thread_id)
  or (public.is_staff() and public.is_chat_thread_member(thread_id))
)
with check (
  not private.is_community_staff_direct_thread(thread_id)
  or (public.is_staff() and public.is_chat_thread_member(thread_id))
);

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
  v_actor_role public.user_role;
  v_other_role public.user_role;
  v_first text := nullif(btrim(p_first_message), '');
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;
  if p_other_user_id is null or p_other_user_id = v_actor then
    raise exception 'invalid_participant';
  end if;

  select p.alias, p.role
    into v_actor_alias, v_actor_role
  from public.profiles p
  where p.id = v_actor and p.deleted_at is null;
  if not found then
    raise exception 'profile_not_found';
  end if;

  select p.alias, p.role
    into v_other_alias, v_other_role
  from public.profiles p
  where p.id = p_other_user_id and p.deleted_at is null;
  if not found then
    raise exception 'other_profile_not_found';
  end if;

  if v_other_role in ('staff'::public.user_role, 'admin'::public.user_role)
     and v_actor_role not in ('staff'::public.user_role, 'admin'::public.user_role) then
    raise exception 'staff_contact_requires_faq_needs';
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
  values (v_pair_key, 'direct'::public.thread_kind)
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

revoke all on function public.get_or_create_thread(uuid, text)
  from public, anon;
grant execute on function public.get_or_create_thread(uuid, text)
  to authenticated;

create or replace function public.send_message(
  p_thread_id uuid,
  p_text text,
  p_as_chapter boolean default false,
  p_client_message_id uuid default null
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
  v_existing record;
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

  if v_kind = 'direct'::public.thread_kind then
    select m.user_id into v_other
    from public.chat_thread_members m
    where m.thread_id = p_thread_id
      and m.user_id <> v_actor
    limit 1;

    if exists (
      select 1
      from public.chat_thread_members m
      join public.profiles p on p.id = m.user_id
      where m.thread_id = p_thread_id
        and m.user_id <> v_actor
        and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
    ) and not public.is_staff() then
      raise exception 'staff_contact_requires_faq_needs';
    end if;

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

  if p_client_message_id is not null then
    select m.id, m.thread_id, m.sender_id, m.text, m.sent_as_chapter
      into v_existing
    from public.chat_messages m
    where m.client_message_id = p_client_message_id
    limit 1;

    if found then
      if v_existing.thread_id = p_thread_id
         and v_existing.sender_id is not distinct from v_sender
         and v_existing.text = btrim(p_text)
         and v_existing.sent_as_chapter = p_as_chapter then
        return v_existing.id;
      end if;
      raise exception 'idempotency_key_reused';
    end if;
  end if;

  insert into public.chat_messages (
    thread_id,
    sender_id,
    sender_alias_snapshot,
    text,
    sent_as_chapter,
    client_message_id
  ) values (
    p_thread_id,
    v_sender,
    coalesce(v_alias, 'TABANG'),
    btrim(p_text),
    p_as_chapter,
    p_client_message_id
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

revoke all on function public.send_message(uuid, text, boolean, uuid)
  from public, anon;
grant execute on function public.send_message(uuid, text, boolean, uuid)
  to authenticated;
