begin;

-- Community users can report platform problems directly to the admin inbox.
-- Chapter staff retain the same ability from About & Help. Admins review but
-- do not submit reports to their own inbox. Read access remains admin-only.
create or replace function public.submit_project_feedback(
  p_category text,
  p_message text
)
returns uuid
language plpgsql
security definer
set search_path = ''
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

  select p.alias, p.role
    into v_alias, v_actor_role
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
    'recipient'::public.user_role,
    'staff'::public.user_role
  ) then
    raise exception 'reporter_role_not_allowed';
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
    reporter_id,
    reporter_alias_snapshot,
    category,
    message
  )
  values (
    v_actor,
    coalesce(v_alias, 'TABANG member'),
    p_category,
    v_message
  )
  returning id into v_feedback_id;

  return v_feedback_id;
end;
$function$;

revoke all on function public.submit_project_feedback(text, text)
  from public, anon;
grant execute on function public.submit_project_feedback(text, text)
  to authenticated;

commit;
