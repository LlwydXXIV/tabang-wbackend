-- Notify community members when staff/admin changes their general profile.
create or replace function public.notify_profile_after_staff_edit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_actor public.profiles;
  v_actor_name text;
  v_subject_name text;
  v_fields text[] := array[]::text[];
begin
  if auth.uid() is null or auth.uid() = new.id or not public.is_staff() then
    return new;
  end if;

  if old.first_name is distinct from new.first_name then
    v_fields := array_append(v_fields, 'first name');
  end if;
  if old.middle_name is distinct from new.middle_name then
    v_fields := array_append(v_fields, 'middle name');
  end if;
  if old.last_name is distinct from new.last_name then
    v_fields := array_append(v_fields, 'last name');
  end if;
  if old.alias is distinct from new.alias then
    v_fields := array_append(v_fields, 'username');
  end if;
  if old.phone is distinct from new.phone then
    v_fields := array_append(v_fields, 'contact number');
  end if;
  if old.barangay is distinct from new.barangay then
    v_fields := array_append(v_fields, 'barangay');
  end if;
  if old.blood_type is distinct from new.blood_type then
    v_fields := array_append(v_fields, 'blood type');
  end if;
  if old.birth_date is distinct from new.birth_date then
    v_fields := array_append(v_fields, 'date of birth');
  end if;
  if old.weight_kg is distinct from new.weight_kg then
    v_fields := array_append(v_fields, 'weight');
  end if;

  if cardinality(v_fields) = 0 then return new; end if;

  select * into v_actor from public.profiles
  where id = auth.uid() and deleted_at is null;

  v_actor_name := coalesce(
    nullif(btrim(v_actor.full_name), ''),
    nullif(btrim(v_actor.alias), ''),
    'Chapter staff'
  );
  v_subject_name := coalesce(
    nullif(btrim(new.full_name), ''),
    nullif(btrim(new.alias), ''),
    'Member'
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    new.id,
    'system'::public.notification_kind,
    'Your profile was updated',
    v_actor_name || ' updated your profile: ' ||
      array_to_string(v_fields, ', ') || '. Contact chapter staff if any correction is needed.',
    'profiles',
    new.id
  );
  return new;
end;
$function$;

revoke all on function public.notify_profile_after_staff_edit()
  from public, anon, authenticated;

drop trigger if exists profiles_notify_staff_edits on public.profiles;
create trigger profiles_notify_staff_edits
after update of first_name, middle_name, last_name, alias, phone,
  barangay, blood_type, birth_date, weight_kg
on public.profiles
for each row execute function public.notify_profile_after_staff_edit();
