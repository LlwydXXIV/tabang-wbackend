-- Make message delivery idempotent across offline retries.
-- The client persists one UUID per queued message and reuses it until accepted.

alter table public.chat_messages
  add column if not exists client_message_id uuid;

create unique index if not exists chat_messages_client_message_id_uidx
  on public.chat_messages (client_message_id)
  where client_message_id is not null;

-- Replace the three-argument RPC so PostgREST has one unambiguous signature.
drop function if exists public.send_message(uuid, text, boolean);

create function public.send_message(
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

  -- A reconnect can retry after the server committed but before the client
  -- received the response. Return the same message for the same request ID.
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

notify pgrst, 'reload schema';
