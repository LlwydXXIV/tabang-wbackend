-- Keep a direct thread private as long as every participant is a
-- staff/admin account. Do not rely on exactly two rows: malformed extra
-- internal memberships must not make the thread visible to all moderators.
-- Retain the role classification for soft-deleted profiles so old internal
-- conversations do not become readable by unrelated staff after deletion.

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
      ) >= 2
      and (
        select count(*)
        from public.chat_thread_members m
        join public.profiles p on p.id = m.user_id
        where m.thread_id = t.id
          and p.role in (
            'staff'::public.user_role,
            'admin'::public.user_role
          )
      ) = (
        select count(*)
        from public.chat_thread_members m
        where m.thread_id = t.id
      )
  );
$$;
