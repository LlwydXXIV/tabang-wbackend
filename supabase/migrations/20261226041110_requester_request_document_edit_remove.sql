-- Let requesters replace/withdraw their own attachments while the parent
-- request is still awaiting review. The request row is locked in both RPCs so
-- a staff decision cannot race an attachment change.
CREATE OR REPLACE FUNCTION public.requester_replace_request_document(
  p_request_id uuid,
  p_kind public.document_kind,
  p_file_name text,
  p_storage_path text,
  p_mime_type text,
  p_size_bytes bigint
)
RETURNS public.request_documents
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'storage', 'pg_temp'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_request public.requests;
  v_actor public.profiles;
  v_document public.request_documents;
  v_kind_label text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT profile.*
  INTO v_actor
  FROM public.profiles AS profile
  WHERE profile.id = v_user_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status
    AND EXISTS (
      SELECT 1
      FROM public.role_capabilities AS capability
      WHERE capability.role = profile.role
        AND capability.capability = 'request_blood'
        AND capability.allowed
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_allowed';
  END IF;

  SELECT request.*
  INTO v_request
  FROM public.requests AS request
  WHERE request.id = p_request_id
    AND request.requester_id = v_user_id
    AND request.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_found_or_not_owned';
  END IF;
  IF v_request.status <> 'pending_review'::public.request_status THEN
    RAISE EXCEPTION 'request_no_longer_editable';
  END IF;

  IF p_kind IS NULL
     OR length(btrim(coalesce(p_file_name, ''))) NOT BETWEEN 1 AND 255
     OR p_mime_type IS NULL
     OR p_mime_type NOT IN ('application/pdf', 'image/jpeg', 'image/png')
     OR p_size_bytes IS NULL
     OR p_size_bytes NOT BETWEEN 1 AND 8388608
     OR p_storage_path IS NULL
     OR p_storage_path !~
       '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}/[A-Za-z0-9_-]+[.](pdf|jpg|jpeg|png)$'
  THEN
    RAISE EXCEPTION 'invalid_request_document';
  END IF;

  IF (storage.foldername(p_storage_path))[1] <> v_user_id::text
     OR (storage.foldername(p_storage_path))[2] <> p_request_id::text
  THEN
    RAISE EXCEPTION 'document_path_mismatch';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM storage.objects AS object
    WHERE object.bucket_id = 'request-documents'
      AND object.name = p_storage_path
  ) THEN
    RAISE EXCEPTION 'document_upload_not_found';
  END IF;

  v_kind_label := CASE p_kind
    WHEN 'doctors_form'::public.document_kind THEN 'doctor request form'
    WHEN 'transfusion_slip'::public.document_kind THEN 'blood transfusion slip'
    WHEN 'patient_id'::public.document_kind THEN 'patient ID'
    WHEN 'typing_result'::public.document_kind THEN 'blood typing result'
  END;

  INSERT INTO public.request_documents (
    request_id,
    kind,
    file_name,
    storage_path,
    mime_type,
    size_bytes,
    uploaded_by,
    updated_at,
    updated_by
  )
  VALUES (
    p_request_id,
    p_kind,
    btrim(p_file_name),
    p_storage_path,
    p_mime_type,
    p_size_bytes,
    v_user_id,
    now(),
    v_user_id
  )
  ON CONFLICT (request_id, kind) DO UPDATE
  SET file_name = EXCLUDED.file_name,
      storage_path = EXCLUDED.storage_path,
      mime_type = EXCLUDED.mime_type,
      size_bytes = EXCLUDED.size_bytes,
      uploaded_by = v_user_id,
      updated_at = now(),
      updated_by = v_user_id
  RETURNING * INTO v_document;

  INSERT INTO public.activity_events (
    kind,
    actor_id,
    subject_id,
    actor_alias_snapshot,
    subject_alias_snapshot,
    summary,
    metadata
  )
  VALUES (
    'application'::public.activity_kind,
    v_user_id,
    v_user_id,
    coalesce(nullif(btrim(v_actor.full_name), ''), v_actor.alias),
    coalesce(nullif(btrim(v_actor.full_name), ''), v_actor.alias),
    'Updated the ' || v_kind_label || ' for blood request ' || p_request_id::text,
    jsonb_build_object(
      'action', 'requester_replace_request_document',
      'request_id', p_request_id,
      'document_kind', p_kind
    )
  );

  INSERT INTO public.notifications (
    user_id,
    kind,
    title,
    body,
    entity_table,
    entity_id
  )
  SELECT
    staff.id,
    'request'::public.notification_kind,
    'Requester updated a request document',
    coalesce(nullif(btrim(v_actor.full_name), ''), v_actor.alias)
      || ' uploaded or replaced the ' || v_kind_label
      || ' for request ' || coalesce(v_request.legacy_id, p_request_id::text)
      || ' before chapter review.',
    'requests',
    p_request_id
  FROM public.profiles AS staff
  WHERE staff.role IN ('staff'::public.user_role, 'admin'::public.user_role)
    AND staff.deleted_at IS NULL
    AND staff.status <> 'suspended'::public.account_status;

  RETURN v_document;
END;
$function$;

CREATE OR REPLACE FUNCTION public.requester_remove_request_document(
  p_document_id uuid
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_actor public.profiles;
  v_request public.requests;
  v_document public.request_documents;
  v_required boolean;
  v_kind_label text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT profile.*
  INTO v_actor
  FROM public.profiles AS profile
  WHERE profile.id = v_user_id
    AND profile.deleted_at IS NULL
    AND profile.status <> 'suspended'::public.account_status
    AND EXISTS (
      SELECT 1
      FROM public.role_capabilities AS capability
      WHERE capability.role = profile.role
        AND capability.capability = 'request_blood'
        AND capability.allowed
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_allowed';
  END IF;

  SELECT document.*
  INTO v_document
  FROM public.request_documents AS document
  WHERE document.id = p_document_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_document_not_found';
  END IF;

  SELECT request.*
  INTO v_request
  FROM public.requests AS request
  WHERE request.id = v_document.request_id
    AND request.requester_id = v_user_id
    AND request.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'request_not_found_or_not_owned';
  END IF;
  IF v_request.status <> 'pending_review'::public.request_status THEN
    RAISE EXCEPTION 'request_no_longer_editable';
  END IF;

  SELECT requirement.is_required
  INTO v_required
  FROM public.document_requirements AS requirement
  WHERE requirement.kind = v_document.kind;
  IF coalesce(v_required, false) THEN
    RAISE EXCEPTION 'required_request_document_must_be_replaced';
  END IF;

  v_kind_label := CASE v_document.kind
    WHEN 'doctors_form'::public.document_kind THEN 'doctor request form'
    WHEN 'transfusion_slip'::public.document_kind THEN 'blood transfusion slip'
    WHEN 'patient_id'::public.document_kind THEN 'patient ID'
    WHEN 'typing_result'::public.document_kind THEN 'blood typing result'
  END;

  DELETE FROM public.request_documents
  WHERE id = p_document_id;

  INSERT INTO public.activity_events (
    kind,
    actor_id,
    subject_id,
    actor_alias_snapshot,
    subject_alias_snapshot,
    summary,
    metadata
  )
  VALUES (
    'application'::public.activity_kind,
    v_user_id,
    v_user_id,
    coalesce(nullif(btrim(v_actor.full_name), ''), v_actor.alias),
    coalesce(nullif(btrim(v_actor.full_name), ''), v_actor.alias),
    'Removed the optional ' || v_kind_label || ' from blood request ' || v_request.id::text,
    jsonb_build_object(
      'action', 'requester_remove_request_document',
      'request_id', v_request.id,
      'document_kind', v_document.kind
    )
  );

  INSERT INTO public.notifications (
    user_id,
    kind,
    title,
    body,
    entity_table,
    entity_id
  )
  SELECT
    staff.id,
    'request'::public.notification_kind,
    'Requester removed an optional request document',
    coalesce(nullif(btrim(v_actor.full_name), ''), v_actor.alias)
      || ' removed the optional ' || v_kind_label
      || ' from request ' || coalesce(v_request.legacy_id, v_request.id::text)
      || ' before chapter review.',
    'requests',
    v_request.id
  FROM public.profiles AS staff
  WHERE staff.role IN ('staff'::public.user_role, 'admin'::public.user_role)
    AND staff.deleted_at IS NULL
    AND staff.status <> 'suspended'::public.account_status;

  -- The caller removes this now-unattached object through Storage. Its
  -- existing RLS helper only permits the request owner to delete an object
  -- after its metadata row has been removed.
  RETURN v_document.storage_path;
END;
$function$;

ALTER FUNCTION public.requester_replace_request_document(
  uuid, public.document_kind, text, text, text, bigint
) OWNER TO postgres;
ALTER FUNCTION public.requester_remove_request_document(uuid) OWNER TO postgres;

REVOKE ALL PRIVILEGES ON FUNCTION public.requester_replace_request_document(
  uuid, public.document_kind, text, text, text, bigint
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL PRIVILEGES ON FUNCTION public.requester_remove_request_document(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.requester_replace_request_document(
  uuid, public.document_kind, text, text, text, bigint
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.requester_remove_request_document(uuid)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
