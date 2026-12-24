begin;

-- Private predicates isolate FAQ & Needs from broad staff/admin policies.
create or replace function private.can_access_faq_needs_pair(p_pair_key text)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.deleted_at is null
      and p.status <> 'suspended'::public.account_status
      and (
        p.role = 'staff'::public.user_role
        or (
          p.role in (
            'user'::public.user_role,
            'donor'::public.user_role,
            'recipient'::public.user_role
          )
          and p_pair_key = 'group:faq-needs:' || p.id::text
        )
      )
  );
$function$;

create or replace function private.is_faq_needs_thread(p_thread_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.chat_threads t
    where t.id = p_thread_id and t.pair_key like 'group:faq-needs:%'
  );
$function$;

create or replace function private.can_access_faq_needs_thread(p_thread_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.chat_threads t
    where t.id = p_thread_id
      and t.pair_key like 'group:faq-needs:%'
      and private.can_access_faq_needs_pair(t.pair_key)
  );
$function$;

create or replace function private.can_access_faq_needs_member(
  p_thread_id uuid,
  p_member_id uuid
)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.chat_threads t
    where t.id = p_thread_id
      and t.pair_key like 'group:faq-needs:%'
      and private.can_access_faq_needs_pair(t.pair_key)
      and (
        p_member_id::text = split_part(t.pair_key, ':', 3)
        or exists (
          select 1 from public.profiles p
          where p.id = p_member_id
            and p.role = 'staff'::public.user_role
            and p.deleted_at is null
            and p.status <> 'suspended'::public.account_status
        )
      )
  );
$function$;

revoke all on function private.can_access_faq_needs_pair(text) from public, anon;
revoke all on function private.is_faq_needs_thread(uuid) from public, anon;
revoke all on function private.can_access_faq_needs_thread(uuid) from public, anon;
revoke all on function private.can_access_faq_needs_member(uuid, uuid) from public, anon;

grant usage on schema private to authenticated;
grant execute on function private.can_access_faq_needs_pair(text) to authenticated;
grant execute on function private.is_faq_needs_thread(uuid) to authenticated;
grant execute on function private.can_access_faq_needs_thread(uuid) to authenticated;
grant execute on function private.can_access_faq_needs_member(uuid, uuid) to authenticated;

-- A reporter can see only their own support thread. Active staff can review
-- every FAQ & Needs thread. Administrators cannot access that inbox.
drop policy if exists faq_needs_threads_staff_or_reporter on public.chat_threads;
create policy faq_needs_threads_staff_or_reporter
on public.chat_threads as restrictive for all to authenticated
using (
  not private.is_faq_needs_thread(id)
  or private.can_access_faq_needs_thread(id)
)
with check (
  pair_key not like 'group:faq-needs:%'
  or private.can_access_faq_needs_pair(pair_key)
);

drop policy if exists faq_needs_members_staff_or_reporter on public.chat_thread_members;
create policy faq_needs_members_staff_or_reporter
on public.chat_thread_members as restrictive for all to authenticated
using (
  not private.is_faq_needs_thread(thread_id)
  or private.can_access_faq_needs_member(thread_id, user_id)
)
with check (
  not private.is_faq_needs_thread(thread_id)
  or private.can_access_faq_needs_member(thread_id, user_id)
);

drop policy if exists faq_needs_messages_staff_or_reporter on public.chat_messages;
create policy faq_needs_messages_staff_or_reporter
on public.chat_messages as restrictive for all to authenticated
using (
  not private.is_faq_needs_thread(thread_id)
  or private.can_access_faq_needs_thread(thread_id)
)
with check (
  not private.is_faq_needs_thread(thread_id)
  or private.can_access_faq_needs_thread(thread_id)
);

-- Community users submit chapter questions and needs to active staff only.
create or replace function public.submit_chapter_feedback(
  p_category text,
  p_message text
)
returns uuid
language plpgsql security definer set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_actor_role public.user_role;
  v_message text := nullif(pg_catalog.btrim(p_message), '');
  v_pair_key text;
  v_thread_id uuid;
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  select p.role into v_actor_role
  from public.profiles p
  where p.id = v_actor
    and p.deleted_at is null
    and p.status <> 'suspended'::public.account_status;

  if not found then
    raise exception 'profile_not_available';
  end if;

  if v_actor_role not in (
    'user'::public.user_role,
    'donor'::public.user_role,
    'recipient'::public.user_role
  ) then
    raise exception 'community_support_only';
  end if;

  if p_category is null or p_category not in (
    'Donor registration / eligibility',
    'Blood request / appointment',
    'Blood drive / chapter operations',
    'Account or profile assistance',
    'Other question or need'
  ) then
    raise exception 'invalid_feedback_category';
  end if;

  if v_message is null
     or pg_catalog.length(v_message) < 5
     or pg_catalog.length(v_message) > 3900 then
    raise exception 'invalid_feedback_message';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.role = 'staff'::public.user_role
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
      select 1 from public.profiles p
      where p.id = m.user_id
        and p.role = 'staff'::public.user_role
        and p.status <> 'suspended'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (thread_id, user_id, alias_snapshot)
  select v_thread_id, p.id, coalesce(p.alias, 'TABANG member')
  from public.profiles p
  where p.id = v_actor
     or (
       p.role = 'staff'::public.user_role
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
$function$;

revoke all on function public.submit_chapter_feedback(text, text) from public, anon;
grant execute on function public.submit_chapter_feedback(text, text) to authenticated;

-- Only active chapter staff can submit System Reports & Issues. Admins receive
-- and resolve these reports; community accounts use FAQ & Needs instead.
create or replace function public.submit_project_feedback(
  p_category text,
  p_message text
)
returns uuid
language plpgsql security definer set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_alias text;
  v_actor_role public.user_role;
  v_message text := nullif(pg_catalog.btrim(p_message), '');
  v_feedback_id uuid;
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  select p.alias, p.role into v_alias, v_actor_role
  from public.profiles p
  where p.id = v_actor
    and p.deleted_at is null
    and p.status <> 'suspended'::public.account_status;

  if not found then
    raise exception 'profile_not_available';
  end if;

  if v_actor_role <> 'staff'::public.user_role then
    raise exception 'staff_only';
  end if;

  if p_category is null or p_category not in (
    'System issue',
    'Data correction',
    'Feedback or suggestion',
    'Report a problem'
  ) then
    raise exception 'invalid_feedback_category';
  end if;

  if v_message is null
     or pg_catalog.length(v_message) < 5
     or pg_catalog.length(v_message) > 3900 then
    raise exception 'invalid_feedback_message';
  end if;

  insert into public.project_feedback (
    reporter_id, reporter_alias_snapshot, category, message
  )
  values (
    v_actor, coalesce(v_alias, 'TABANG member'), p_category, v_message
  )
  returning id into v_feedback_id;

  return v_feedback_id;
end;
$function$;

revoke all on function public.submit_project_feedback(text, text) from public, anon;
grant execute on function public.submit_project_feedback(text, text) to authenticated;

-- The staff/admin room initializer remains callable by either chapter role,
-- but only active staff are members of the FAQ & Needs inbox.
create or replace function public.sync_staff_support_memberships()
returns integer
language plpgsql security definer set search_path = ''
as $function$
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
    and t.pair_key like 'group:faq-needs:%'
    and m.user_id::text <> pg_catalog.split_part(t.pair_key, ':', 3)
    and not exists (
      select 1 from public.profiles p
      where p.id = m.user_id
        and p.role = 'staff'::public.user_role
        and p.status <> 'suspended'::public.account_status
        and p.deleted_at is null
    );

  insert into public.chat_thread_members (thread_id, user_id, alias_snapshot)
  select t.id, p.id, coalesce(p.alias, 'TABANG member')
  from public.chat_threads t
  cross join public.profiles p
  where t.pair_key like 'group:faq-needs:%'
    and p.role = 'staff'::public.user_role
    and p.status <> 'suspended'::public.account_status
    and p.deleted_at is null
  on conflict (thread_id, user_id) do update
    set alias_snapshot = excluded.alias_snapshot;

  get diagnostics v_changed = row_count;
  return v_changed;
end;
$function$;

revoke all on function public.sync_staff_support_memberships() from public, anon;
grant execute on function public.sync_staff_support_memberships() to authenticated;

delete from public.chat_thread_members m
using public.chat_threads t, public.profiles p
where t.id = m.thread_id
  and t.pair_key like 'group:faq-needs:%'
  and p.id = m.user_id
  and p.role <> 'staff'::public.user_role
  and p.id::text <> pg_catalog.split_part(t.pair_key, ':', 3);

insert into public.chat_thread_members (thread_id, user_id, alias_snapshot)
select t.id, p.id, coalesce(p.alias, 'TABANG member')
from public.chat_threads t
cross join public.profiles p
where t.pair_key like 'group:faq-needs:%'
  and p.role = 'staff'::public.user_role
  and p.status <> 'suspended'::public.account_status
  and p.deleted_at is null
on conflict (thread_id, user_id) do update
set alias_snapshot = excluded.alias_snapshot;

commit;
