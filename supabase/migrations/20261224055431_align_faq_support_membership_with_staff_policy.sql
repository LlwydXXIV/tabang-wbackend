-- Keep FAQ & Needs membership aligned with public.is_staff(): active staff/admin
-- means not suspended and not deleted; verification is a donor credential,
-- not a prerequisite for staff workspace access.
create or replace function public.submit_chapter_feedback(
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
  v_message text := nullif(btrim(p_message), '');
  v_pair_key text;
  v_thread_id uuid;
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
  if not exists (
    select 1
    from public.profiles p
    where p.id = v_actor
      and p.deleted_at is null
      and p.status <> 'suspended'::public.account_status
  ) then
    raise exception 'profile_not_available';
  end if;
  if not exists (
    select 1
    from public.profiles p
    where p.role in ('staff'::public.user_role, 'admin'::public.user_role)
      and p.status <> 'suspended'::public.account_status
      and p.deleted_at is null
  ) then
    raise exception 'support_not_available';
  end if;

  v_pair_key := 'group:faq-needs:' || v_actor::text;
  insert into public.chat_threads (pair_key, kind, group_name)
  values (v_pair_key, 'group'::public.thread_kind, 'FAQ & Needs')
  on conflict (pair_key) do update
    set kind = 'group'::public.thread_kind,
        group_name = 'FAQ & Needs',
        updated_at = public.chat_threads.updated_at
  returning id into v_thread_id;

  delete from public.chat_thread_members m
  where m.thread_id = v_thread_id
    and m.user_id <> v_actor
    and not exists (
      select 1
      from public.profiles p
      where p.id = m.user_id
        and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
        and p.status <> 'suspended'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (thread_id, user_id, alias_snapshot)
  select v_thread_id, p.id, coalesce(p.alias, 'TABANG member')
  from public.profiles p
  where p.id = v_actor
     or (
       p.role in ('staff'::public.user_role, 'admin'::public.user_role)
       and p.status <> 'suspended'::public.account_status
       and p.deleted_at is null
     )
  on conflict (thread_id, user_id) do update
    set alias_snapshot = excluded.alias_snapshot;

  perform public.send_message(
    v_thread_id,
    '[' || p_category || '] ' || v_message,
    false
  );
  return v_thread_id;
end;
$$;

create or replace function public.sync_staff_support_memberships()
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_changed integer := 0;
begin
  if v_actor is null or not public.is_staff() then
    raise exception 'staff_only';
  end if;

  delete from public.chat_thread_members m
  using public.chat_threads t
  where t.id = m.thread_id
    and t.kind = 'group'::public.thread_kind
    and t.group_name = 'FAQ & Needs'
    and m.user_id::text <> split_part(t.pair_key, ':', 3)
    and not exists (
      select 1
      from public.profiles p
      where p.id = m.user_id
        and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
        and p.status <> 'suspended'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (thread_id, user_id, alias_snapshot)
  select t.id, p.id, coalesce(p.alias, 'TABANG member')
  from public.chat_threads t
  cross join public.profiles p
  where t.kind = 'group'::public.thread_kind
    and t.group_name = 'FAQ & Needs'
    and p.role in ('staff'::public.user_role, 'admin'::public.user_role)
    and p.status <> 'suspended'::public.account_status
    and p.deleted_at is null
  on conflict (thread_id, user_id) do update
    set alias_snapshot = excluded.alias_snapshot;

  get diagnostics v_changed = row_count;
  return v_changed;
end;
$$;
