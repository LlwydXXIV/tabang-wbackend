begin;

-- Every account, regardless of role, receives the same public handle format.
-- The 12-character random suffix is checked against the unique public_handle
-- column before assignment. Existing handles are updated in place so the
-- identity-projection trigger also refreshes cached public labels.
create or replace function public.assign_public_user_handle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_candidate text;
begin
  loop
    v_candidate := 'user#' || pg_catalog.upper(
      pg_catalog.substr(
        pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
        1,
        12
      )
    );

    exit when not exists (
      select 1
      from public.profiles p
      where p.public_handle = v_candidate
    );
  end loop;

  new.public_handle := v_candidate;
  return new;
end;
$function$;

revoke all on function public.assign_public_user_handle()
  from public, anon, authenticated;

drop trigger if exists profiles_assign_role_public_handle on public.profiles;
drop function if exists public.assign_role_public_handle();

create trigger profiles_assign_public_user_handle
before insert on public.profiles
for each row execute function public.assign_public_user_handle();

-- Replace every existing role-prefixed handle with a stable random account ID.
do $migration$
declare
  v_profile record;
  v_candidate text;
begin
  for v_profile in
    select p.id
    from public.profiles p
    order by p.id
  loop
    loop
      v_candidate := 'user#' || pg_catalog.upper(
        pg_catalog.substr(
          pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
          1,
          12
        )
      );

      exit when not exists (
        select 1
        from public.profiles existing
        where existing.public_handle = v_candidate
          and existing.id is distinct from v_profile.id
      );
    end loop;

    update public.profiles p
    set public_handle = v_candidate
    where p.id = v_profile.id
      and p.public_handle is distinct from v_candidate;
  end loop;
end;
$migration$;

commit;
