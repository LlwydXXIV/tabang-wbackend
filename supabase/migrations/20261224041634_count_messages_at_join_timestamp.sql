-- Preserve the first message in a direct thread when its insert shares
-- the same transaction timestamp as the two membership rows. Messages before
-- a later-joining staff member's joined_at remain historical, not unread.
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
    and msg.sent_at > coalesce(
      m.last_read_at,
      m.joined_at - interval '1 microsecond'
    );
$$;
