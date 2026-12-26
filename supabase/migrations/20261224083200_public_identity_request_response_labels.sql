begin;

-- Keep donor response cards aligned with the selected public identity. This
-- updates existing snapshots when the donor changes the privacy preference.
create or replace function public.sync_public_identity_projections()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_display_name text;
begin
  v_display_name := case
    when new.show_real_name then coalesce(
      nullif(pg_catalog.btrim(new.full_name), ''),
      new.public_handle
    )
    else new.public_handle
  end;

  update public.donor_directory_public
  set display_name = v_display_name
  where user_id = new.id;

  update public.chat_directory_public
  set alias = v_display_name,
      role = new.role,
      barangay = case when new.share_barangay then new.barangay else null::text end,
      photo_path = new.photo_path
  where user_id = new.id
    and new.deleted_at is null
    and new.status <> 'suspended'::public.account_status;

  update public.chat_thread_members m
  set alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    else v_display_name
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.user_id = new.id;

  update public.chat_messages m
  set sender_alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    else v_display_name
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.sender_id = new.id
    and m.sent_as_chapter is not true;

  update public.request_responses
  set donor_handle_snapshot = v_display_name
  where donor_id = new.id;

  if new.deleted_at is null
     and new.status <> 'suspended'::public.account_status then
    insert into public.chat_directory_public (
      user_id, alias, role, barangay, photo_path
    )
    values (
      new.id,
      v_display_name,
      new.role,
      case when new.share_barangay then new.barangay else null::text end,
      new.photo_path
    )
    on conflict (user_id) do update
    set alias = excluded.alias,
        role = excluded.role,
        barangay = excluded.barangay,
        photo_path = excluded.photo_path;
  else
    delete from public.chat_directory_public
    where user_id = new.id;
  end if;

  return new;
end;
$function$;

create or replace function public.respond_to_request(
  p_request_id uuid,
  p_message text default null
)
returns public.request_responses
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_donor_id uuid := auth.uid();
  v_request public.requests;
  v_donor public.profiles;
  v_local_today date := (now() at time zone 'Asia/Manila')::date;
  v_min_age integer;
  v_max_age integer;
  v_min_weight numeric(5,2);
  v_away_after_days integer;
  v_cooldown_days integer;
  v_public_label text;
  v_response public.request_responses;
begin
  if v_donor_id is null then
    raise exception 'not_authenticated';
  end if;

  select request.*
  into v_request
  from public.requests as request
  where request.id = p_request_id
  for update;
  if not found then
    raise exception 'request_not_found';
  end if;

  if v_request.requester_id = v_donor_id then
    raise exception 'request_owner_cannot_respond';
  end if;
  if v_request.status <> 'open'::public.request_status
     or v_request.deleted_at is not null
     or v_request.source <> 'donor_network'::public.request_source
     or not v_request.post_to_donor_network
     or v_request.units_fulfilled >= v_request.units_needed then
    raise exception 'request_not_accepting_responses';
  end if;

  select profile.*
  into v_donor
  from public.profiles as profile
  where profile.id = v_donor_id
    and profile.deleted_at is null
  for share;
  if not found or v_donor.role <> 'donor'::public.user_role then
    raise exception 'donor_only';
  end if;

  v_public_label := case
    when v_donor.show_real_name then coalesce(
      nullif(btrim(v_donor.full_name), ''),
      v_donor.public_handle
    )
    else v_donor.public_handle
  end;

  select settings.min_age, settings.max_age, settings.min_weight_kg,
         settings.away_after_days
  into v_min_age, v_max_age, v_min_weight, v_away_after_days
  from public.chapter_settings as settings
  where settings.id = 1;
  if not found then
    raise exception 'chapter_settings_missing';
  end if;

  select component.cooldown_days
  into v_cooldown_days
  from public.blood_components as component
  where component.code = v_request.component;
  if v_cooldown_days is null then
    raise exception 'component_settings_missing';
  end if;

  if v_donor.status <> 'verified'::public.account_status
     or not v_donor.blood_card_verified
     or v_donor.blood_type is null
     or v_donor.birth_date is null
     or v_donor.birth_date > (v_local_today - make_interval(years => v_min_age))::date
     or v_donor.birth_date < (v_local_today - make_interval(years => v_max_age))::date
     or v_donor.weight_kg is null
     or v_donor.weight_kg < v_min_weight
     or not v_donor.is_available
     or (v_donor.last_active_at is not null
         and v_donor.last_active_at <= now() - make_interval(days => v_away_after_days))
     or (v_donor.allowed_components is not null
         and not (v_request.component = any(v_donor.allowed_components)))
     or (v_donor.last_donation_date is not null
         and v_donor.last_donation_date + v_cooldown_days > v_local_today) then
    raise exception 'donor_not_eligible';
  end if;

  if not public.can_donate_component(
    v_donor.blood_type, v_request.blood_type, v_request.component
  ) then
    raise exception 'incompatible_blood_type';
  end if;

  if exists (
    select 1
    from public.request_responses as existing
    where existing.request_id = p_request_id
      and existing.donor_id = v_donor_id
  ) then
    raise exception 'duplicate_response';
  end if;

  insert into public.request_responses (
    request_id, donor_id, donor_handle_snapshot, message, status
  ) values (
    p_request_id, v_donor_id, v_public_label,
    nullif(btrim(coalesce(p_message, '')), ''),
    'pending'::public.response_status
  ) returning * into v_response;

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    v_request.requester_id,
    'response'::public.notification_kind,
    'New donor response',
    v_public_label || ' responded to your blood request.',
    'requests',
    p_request_id
  );

  return v_response;
end;
$function$;

revoke all on function public.respond_to_request(uuid, text)
  from public, anon;
grant execute on function public.respond_to_request(uuid, text)
  to authenticated;

commit;
