-- Return the authenticated account's unread message count without
-- loading every conversation and message into the client.
create or replace function public.unread_chat_message_count()
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select count(*)::integer
  from public.chat_thread_members m
  join public.chat_messages msg
    on msg.thread_id = m.thread_id
  where m.user_id = auth.uid()
    and auth.uid() is not null
    and msg.sender_id is not null
    and msg.sender_id <> auth.uid()
    and msg.deleted_at is null
    and (
      m.last_read_at is null
      or msg.sent_at > m.last_read_at
    );
$$;

revoke all on function public.unread_chat_message_count()
  from public, anon;
grant execute on function public.unread_chat_message_count()
  to authenticated;
