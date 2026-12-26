-- Return the safe chat directory with internal usernames visible only to
-- active staff/admin viewers. The public projection remains a table protected
-- by RLS; do not replace it with a view.
create or replace function public.chat_directory_for_current_user()
returns table (
  user_id uuid,
  alias text,
  role public.user_role,
  barangay text,
  photo_path text
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then
    raise exception 'not_authenticated';
  end if;

  return query
  select
    directory.user_id,
    case
      when public.is_staff()
        and directory.role in (
          'staff'::public.user_role,
          'admin'::public.user_role
        )
        then coalesce(
          nullif(pg_catalog.btrim(profile.alias), ''),
          profile.public_handle
        )
      else directory.alias
    end as alias,
    directory.role,
    directory.barangay,
    directory.photo_path
  from public.chat_directory_public as directory
  join public.profiles as profile
    on profile.id = directory.user_id
  where public.can_view_chat_directory_user(directory.user_id)
  order by 2;
end;
$function$;

revoke all on function public.chat_directory_for_current_user()
  from public, anon;
grant execute on function public.chat_directory_for_current_user()
  to authenticated;

notify pgrst, 'reload schema';
