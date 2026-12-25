-- Allow authorized staff to replace/add request documents through a checked RPC.
alter table public.request_documents
  add column if not exists updated_at timestamptz not null default now(),
  add column if not exists updated_by uuid references public.profiles(id);

drop policy if exists request_documents_update_staff on public.request_documents;
create policy request_documents_update_staff
  on public.request_documents for update to authenticated
  using (public.is_staff())
  with check (public.is_staff() and updated_by = auth.uid());

drop policy if exists request_documents_insert_staff_storage on storage.objects;
create policy request_documents_insert_staff_storage
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'request-documents'
    and public.is_staff()
    and exists (
      select 1 from public.requests request
      where request.id::text = (storage.foldername(name))[2]
        and request.requester_id::text = (storage.foldername(name))[1]
    )
  );

create or replace function public.staff_replace_request_document(
  p_request_id uuid,
  p_kind public.document_kind,
  p_file_name text,
  p_storage_path text,
  p_mime_type text,
  p_size_bytes bigint
)
returns public.request_documents
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_request public.requests;
  v_document public.request_documents;
  v_old_path text;
  v_actor public.profiles;
  v_subject public.profiles;
  v_actor_name text;
  v_subject_name text;
  v_kind_label text;
begin
  if not public.is_staff() then raise exception 'staff_only'; end if;
  if length(btrim(coalesce(p_file_name,''))) not between 1 and 255 then
    raise exception 'invalid_document_name';
  end if;
  if p_mime_type not in ('application/pdf','image/jpeg','image/png')
     or p_size_bytes < 1 or p_size_bytes > 8388608 then
    raise exception 'invalid_document_file';
  end if;
  if p_storage_path !~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}/[A-Za-z0-9_-]+\.(pdf|jpg|jpeg|png)$' then
    raise exception 'invalid_document_path';
  end if;

  select * into v_request from public.requests
  where id = p_request_id for update;
  if v_request.id is null then raise exception 'request_not_found'; end if;

  if (storage.foldername(p_storage_path))[1] <> v_request.requester_id::text
     or (storage.foldername(p_storage_path))[2] <> v_request.id::text then
    raise exception 'document_path_mismatch';
  end if;

  if not exists (
    select 1 from storage.objects
    where bucket_id = 'request-documents' and name = p_storage_path
  ) then
    raise exception 'document_upload_not_found';
  end if;

  select * into v_actor from public.profiles
  where id = auth.uid() and deleted_at is null;
  select * into v_subject from public.profiles
  where id = v_request.requester_id and deleted_at is null;

  v_actor_name := coalesce(nullif(btrim(v_actor.full_name),''),nullif(btrim(v_actor.alias),''),'Chapter staff');
  v_subject_name := coalesce(nullif(btrim(v_subject.full_name),''),nullif(btrim(v_subject.alias),''),'Requester');
  v_kind_label := case p_kind
    when 'doctors_form'::public.document_kind then 'doctor request form'
    when 'transfusion_slip'::public.document_kind then 'blood transfusion slip'
    when 'patient_id'::public.document_kind then 'patient ID'
    when 'typing_result'::public.document_kind then 'blood typing result'
  end;

  select storage_path into v_old_path
  from public.request_documents
  where request_id = p_request_id and kind = p_kind
  for update;

  insert into public.request_documents (
    request_id, kind, file_name, storage_path,
    mime_type, size_bytes, uploaded_by, updated_at, updated_by
  ) values (
    p_request_id, p_kind, p_file_name, p_storage_path,
    p_mime_type, p_size_bytes, auth.uid(), now(), auth.uid()
  )
  on conflict (request_id, kind) do update
  set file_name = excluded.file_name,
      storage_path = excluded.storage_path,
      mime_type = excluded.mime_type,
      size_bytes = excluded.size_bytes,
      uploaded_by = auth.uid(),
      updated_at = now(),
      updated_by = auth.uid()
  returning * into v_document;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'application'::public.activity_kind,
    auth.uid(), v_request.requester_id, v_actor_name, v_subject_name,
    v_actor_name || ' updated the ' || v_kind_label || ' for ' || v_subject_name,
    jsonb_build_object(
      'action','staff_replace_request_document',
      'request_id',p_request_id,
      'document_kind',p_kind,
      'document_id',v_document.id
    )
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    v_request.requester_id,
    'request'::public.notification_kind,
    'Request document updated',
    v_actor_name || ' uploaded or replaced your ' || v_kind_label ||
      ' for request ' || v_request.id::text || '. Open your request to review it.',
    'requests',
    p_request_id
  );

  return v_document;
end;
$function$;

revoke all on function public.staff_replace_request_document(
  uuid, public.document_kind, text, text, text, bigint
) from public, anon;
grant execute on function public.staff_replace_request_document(
  uuid, public.document_kind, text, text, text, bigint
) to authenticated;
