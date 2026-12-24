-- If a member has never opened a thread, count only messages sent after
-- they joined. This prevents new staff/admin members from inheriting the
-- entire history of the shared Staff & Admin room as unread.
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
    and msg.sent_at > coalesce(m.last_read_at, m.joined_at);
$$;
