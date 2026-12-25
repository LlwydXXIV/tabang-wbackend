-- requests has no deleted_at column; keep the staff edit RPC compatible
-- with the live requests table and the request_units release ledger.
create or replace function public.admin_update_request(
  p_request_id uuid,
  p_patient_alias text,
  p_blood_type public.blood_type,
  p_component public.blood_component,
  p_units_needed smallint,
  p_hospital text,
  p_barangay text,
  p_urgency public.request_urgency,
  p_scheduled_for timestamptz default null,
  p_note text default null,
  p_post_to_donor_network boolean default true
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_request public.requests;
  v_actor public.profiles;
  v_subject public.profiles;
  v_actor_name text;
  v_subject_name text;
  v_fields text[] := array[]::text[];
begin
  if not public.is_staff() then raise exception 'staff_only'; end if;
  if length(btrim(coalesce(p_patient_alias,''))) not between 2 and 80
     or length(btrim(coalesce(p_hospital,''))) not between 2 and 160
     or length(btrim(coalesce(p_barangay,''))) not between 2 and 120
     or length(coalesce(p_note,'')) > 1000
     or p_units_needed < 1 or p_units_needed > 100 then
    raise exception 'invalid_request_fields';
  end if;

  select * into v_request
  from public.requests
  where id = p_request_id
  for update;
  if v_request.id is null then raise exception 'request_not_found'; end if;

  if (
    v_request.blood_type is distinct from p_blood_type
    or v_request.component is distinct from p_component
    or v_request.units_needed is distinct from p_units_needed
  ) and exists (
    select 1 from public.request_units ru
    where ru.request_id = p_request_id and ru.released_at is null
  ) then
    raise exception 'cannot_change_inventory_details_while_units_reserved';
  end if;

  if v_request.patient_alias is distinct from btrim(p_patient_alias) then v_fields := array_append(v_fields,'patient reference'); end if;
  if v_request.blood_type is distinct from p_blood_type then v_fields := array_append(v_fields,'blood type'); end if;
  if v_request.component is distinct from p_component then v_fields := array_append(v_fields,'component'); end if;
  if v_request.units_needed is distinct from p_units_needed then v_fields := array_append(v_fields,'units needed'); end if;
  if v_request.hospital is distinct from btrim(p_hospital) then v_fields := array_append(v_fields,'hospital'); end if;
  if v_request.barangay is distinct from btrim(p_barangay) then v_fields := array_append(v_fields,'barangay'); end if;
  if v_request.urgency is distinct from p_urgency then v_fields := array_append(v_fields,'urgency'); end if;
  if v_request.scheduled_for is distinct from p_scheduled_for then v_fields := array_append(v_fields,'booked slot'); end if;
  if v_request.note is distinct from nullif(btrim(p_note),'') then v_fields := array_append(v_fields,'request note'); end if;
  if v_request.post_to_donor_network is distinct from p_post_to_donor_network then v_fields := array_append(v_fields,'donor-network preference'); end if;
  if cardinality(v_fields) = 0 then return false; end if;

  update public.requests
  set patient_alias = btrim(p_patient_alias),
      blood_type = p_blood_type,
      component = p_component,
      units_needed = p_units_needed,
      hospital = btrim(p_hospital),
      barangay = btrim(p_barangay),
      urgency = p_urgency,
      scheduled_for = p_scheduled_for,
      note = nullif(btrim(p_note),''),
      post_to_donor_network = p_post_to_donor_network,
      updated_at = now()
  where id = p_request_id;

  select * into v_actor from public.profiles where id = auth.uid() and deleted_at is null;
  select * into v_subject from public.profiles where id = v_request.requester_id and deleted_at is null;
  v_actor_name := coalesce(nullif(btrim(v_actor.full_name),''),nullif(btrim(v_actor.alias),''),'Chapter staff');
  v_subject_name := coalesce(nullif(btrim(v_subject.full_name),''),nullif(btrim(v_subject.alias),''),'Requester');

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'application'::public.activity_kind,
    auth.uid(), v_request.requester_id, v_actor_name, v_subject_name,
    v_actor_name || ' edited request details for ' || v_subject_name || ': ' || array_to_string(v_fields, ', '),
    jsonb_build_object('action','admin_update_request','request_id',p_request_id,'changed_fields',to_jsonb(v_fields))
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    v_request.requester_id,
    'request'::public.notification_kind,
    'Your blood request was updated',
    v_actor_name || ' updated your blood request: ' || array_to_string(v_fields, ', ') ||
      '. Open Requests to review the changes.',
    'requests', p_request_id
  );
  return true;
end;
$function$;

revoke all on function public.admin_update_request(
  uuid, text, public.blood_type, public.blood_component, smallint,
  text, text, public.request_urgency, timestamptz, text, boolean
) from public, anon;
grant execute on function public.admin_update_request(
  uuid, text, public.blood_type, public.blood_component, smallint,
  text, text, public.request_urgency, timestamptz, text, boolean
) to authenticated;
