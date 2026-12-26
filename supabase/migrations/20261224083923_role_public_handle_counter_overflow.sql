begin;

-- Keep role IDs unique even after a role has more than 9,999 accounts.
-- The four-digit minimum width remains for ordinary accounts; larger counters
-- expand naturally instead of being truncated by lpad().
create or replace function public.assign_role_public_handle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_next bigint;
  v_suffix text;
begin
  if tg_op = 'UPDATE' and new.role is not distinct from old.role then
    return new;
  end if;

  insert into public.role_public_handle_counters (role, last_value)
  values (new.role, 1)
  on conflict (role) do update
    set last_value = public.role_public_handle_counters.last_value + 1
  returning last_value into v_next;

  v_suffix := case
    when v_next < 10000 then pg_catalog.lpad(v_next::text, 4, '0')
    else v_next::text
  end;

  new.public_handle := pg_catalog.lower(new.role::text) || v_suffix;
  return new;
end;
$function$;

revoke all on function public.assign_role_public_handle()
  from public, anon, authenticated;

commit;
