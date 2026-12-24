-- Keep staff/admin one-to-one conversations private to their participants.
-- Staff still moderate community threads, and the shared Staff & Admin room
-- remains available to every active staff/admin account.

create or replace function private.is_staff_direct_thread(p_thread_id uuid)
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
      ) = 2
      and (
        select count(*)
        from public.chat_thread_members m
        join public.profiles p on p.id = m.user_id
        where m.thread_id = t.id
          and p.role in (
            'staff'::public.user_role,
            'admin'::public.user_role
          )
          and p.deleted_at is null
      ) = 2
  );
$$;

revoke all on function private.is_staff_direct_thread(uuid)
  from public, anon;
grant execute on function private.is_staff_direct_thread(uuid)
  to authenticated;

drop policy if exists staff_direct_threads_are_participant_only
  on public.chat_threads;
create policy staff_direct_threads_are_participant_only
on public.chat_threads as restrictive
for all to authenticated
using (
  not private.is_staff_direct_thread(id)
  or (
    public.is_staff()
    and public.is_chat_thread_member(id)
  )
)
with check (
  not private.is_staff_direct_thread(id)
  or (
    public.is_staff()
    and public.is_chat_thread_member(id)
  )
);

drop policy if exists staff_direct_members_are_participant_only
  on public.chat_thread_members;
create policy staff_direct_members_are_participant_only
on public.chat_thread_members as restrictive
for all to authenticated
using (
  not private.is_staff_direct_thread(thread_id)
  or (
    public.is_staff()
    and public.is_chat_thread_member(thread_id)
  )
)
with check (
  not private.is_staff_direct_thread(thread_id)
  or (
    public.is_staff()
    and public.is_chat_thread_member(thread_id)
  )
);

drop policy if exists staff_direct_messages_are_participant_only
  on public.chat_messages;
create policy staff_direct_messages_are_participant_only
on public.chat_messages as restrictive
for all to authenticated
using (
  not private.is_staff_direct_thread(thread_id)
  or (
    public.is_staff()
    and public.is_chat_thread_member(thread_id)
  )
)
with check (
  not private.is_staff_direct_thread(thread_id)
  or (
    public.is_staff()
    and public.is_chat_thread_member(thread_id)
  )
);
