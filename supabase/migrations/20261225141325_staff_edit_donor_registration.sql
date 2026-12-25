-- Staff/admin can correct donor application fields after submission.
create or replace function public.admin_update_donor_application(
  p_application_id uuid,
  p_has_existing_card boolean,
  p_card_number text default null,
  p_preferred_visit date default null,
  p_note text default null,
  p_staff_note text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_application public.donor_applications;
  v_actor public.profiles;
  v_subject public.profiles;
  v_actor_name text;
  v_subject_name text;
begin
  if not public.is_staff() then raise exception 'staff_only'; end if;
  if length(coalesce(p_card_number,'')) > 100
     or length(coalesce(p_note,'')) > 1000
     or length(coalesce(p_staff_note,'')) > 1000 then
    raise exception 'donor_application_field_too_long';
  end if;
  if p_preferred_visit is not null and p_preferred_visit < current_date then
    raise exception 'preferred_visit_in_past';
  end if;

  select * into v_application from public.donor_applications
  where id = p_application_id for update;
  if v_application.id is null then raise exception 'donor_application_not_found'; end if;

  select * into v_actor from public.profiles
  where id = auth.uid() and deleted_at is null;
  select * into v_subject from public.profiles
  where id = v_application.user_id and deleted_at is null;
  if v_subject.id is null then raise exception 'applicant_not_found'; end if;

  v_actor_name := coalesce(nullif(btrim(v_actor.full_name),''),nullif(btrim(v_actor.alias),''),'Chapter staff');
  v_subject_name := coalesce(nullif(btrim(v_subject.full_name),''),nullif(btrim(v_subject.alias),''),'Applicant');

  update public.donor_applications
  set has_existing_card = p_has_existing_card,
      card_number = case when p_has_existing_card then nullif(btrim(p_card_number),'') else null end,
      preferred_visit = p_preferred_visit,
      note = nullif(btrim(p_note),''),
      staff_note = nullif(btrim(p_staff_note),''),
      updated_at = now()
  where id = p_application_id;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'application'::public.activity_kind,
    auth.uid(), v_application.user_id, v_actor_name, v_subject_name,
    v_actor_name || ' edited donor registration for ' || v_subject_name,
    jsonb_build_object('action','admin_edit_donor_application','application_id',p_application_id)
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    v_application.user_id,
    'application'::public.notification_kind,
    'Donor registration details updated',
    v_actor_name || ' updated information in your donor registration. Open Donor Hub to review the changes.',
    'donor_applications', p_application_id
  );
  return true;
end;
$function$;

revoke all on function public.admin_update_donor_application(uuid, boolean, text, date, text, text)
  from public, anon;
grant execute on function public.admin_update_donor_application(uuid, boolean, text, date, text, text)
  to authenticated;
