-- Keep applicant self-resubmissions from creating a false staff-decision notification.
-- This function only sends notifications when an authenticated staff/admin
-- account is the actor recorded on the application decision.
create or replace function public.notify_donor_application_owner()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_actor_name text;
  v_document_list text;
  v_title text;
  v_body text;
  v_documents_changed boolean;
begin
  if auth.uid() is null
     or not public.is_staff()
     or new.decided_by is distinct from auth.uid() then
    return new;
  end if;

  v_documents_changed :=
    new.requested_documents is distinct from old.requested_documents
    or new.decided_by is distinct from old.decided_by;

  if new.status is not distinct from old.status
     and not (
       new.status = 'documents_requested'::public.donor_application_status
       and v_documents_changed
     )
  then
    return new;
  end if;

  select coalesce(
    nullif(btrim(profile.full_name), ''),
    nullif(btrim(profile.alias), ''),
    'Chapter staff'
  )
  into v_actor_name
  from public.profiles profile
  where profile.id = auth.uid() and profile.deleted_at is null;

  v_actor_name := coalesce(v_actor_name, 'Chapter staff');
  v_document_list := nullif(array_to_string(new.requested_documents, ', '), '');

  v_title := case new.status::text
    when 'verified' then 'Donor application approved'
    when 'documents_requested' then 'More documents requested'
    when 'rejected' then 'Donor application not accepted'
    else 'Donor application updated'
  end;

  v_body := case new.status::text
    when 'verified' then
      'Your donor application was approved by ' || v_actor_name ||
      '. Your account is now registered as a donor.'
    when 'documents_requested' then
      'Additional documents were requested by ' || v_actor_name ||
      case when v_document_list is null then '.'
        else ': ' || v_document_list || '.' end ||
      ' Open Donor Hub to review the requirements.'
    when 'rejected' then
      'Your donor application was not accepted by ' || v_actor_name ||
      '. Your previous account type remains unchanged.'
    else
      'Your donor application was updated by ' || v_actor_name ||
      '. Open Donor Hub to review its status.'
  end;

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  )
  select new.user_id,
    'application'::public.notification_kind,
    v_title,
    left(v_body, 1000),
    'donor_applications',
    new.id
  where exists (
    select 1 from public.profiles profile
    where profile.id = new.user_id and profile.deleted_at is null
  );

  return new;
end;
$function$;

revoke all on function public.notify_donor_application_owner()
  from public, anon, authenticated;
