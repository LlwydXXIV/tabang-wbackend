-- Allow only active system administrators to upload public blood-drive thumbnails.
-- Drive proposals stay image-free; an administrator can attach an image as part
-- of the approval transition. The approved-drive projection already syncs photo_path.

INSERT INTO storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
)
VALUES (
  'blood-drive-thumbnails',
  'blood-drive-thumbnails',
  true,
  5242880,
  ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
)
ON CONFLICT (id) DO UPDATE
SET
  name = EXCLUDED.name,
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS blood_drive_thumbnails_admin_insert
  ON storage.objects;
CREATE POLICY blood_drive_thumbnails_admin_insert
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'blood-drive-thumbnails'
    AND public.is_admin()
  );

DROP POLICY IF EXISTS blood_drive_thumbnails_admin_delete
  ON storage.objects;
CREATE POLICY blood_drive_thumbnails_admin_delete
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'blood-drive-thumbnails'
    AND public.is_admin()
  );

CREATE OR REPLACE FUNCTION public.approve_drive_with_thumbnail(
  p_drive_id uuid,
  p_photo_path text DEFAULT NULL
)
RETURNS public.blood_drives
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'storage', 'pg_temp'
AS $function$
DECLARE
  acting_user uuid := auth.uid();
  acting_alias text;
  drive public.blood_drives;
  resulting_drive public.blood_drives;
  object_path text;
BEGIN
  IF acting_user IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'admin_only';
  END IF;

  SELECT p.alias INTO acting_alias
  FROM public.profiles AS p
  WHERE p.id = acting_user
    AND p.deleted_at IS NULL
    AND p.status <> 'suspended'::public.account_status;
  IF acting_alias IS NULL THEN
    RAISE EXCEPTION 'account_unavailable';
  END IF;

  SELECT d.* INTO drive
  FROM public.blood_drives AS d
  WHERE d.id = p_drive_id
  FOR UPDATE;
  IF drive.id IS NULL THEN
    RAISE EXCEPTION 'drive_not_found';
  END IF;
  IF drive.approval <> 'pending'::public.drive_approval THEN
    RAISE EXCEPTION 'drive_state_conflict';
  END IF;

  IF p_photo_path IS NOT NULL THEN
    IF left(
      p_photo_path,
      length('blood-drive-thumbnails/' || p_drive_id::text || '/')
    ) <> 'blood-drive-thumbnails/' || p_drive_id::text || '/' THEN
      RAISE EXCEPTION 'invalid_drive_thumbnail_path';
    END IF;

    object_path := substring(
      p_photo_path FROM length('blood-drive-thumbnails/') + 1
    );
    IF object_path !~ (
      '^' || p_drive_id::text || '/[0-9]+\.(jpg|jpeg|png|webp)$'
    ) THEN
      RAISE EXCEPTION 'invalid_drive_thumbnail_path';
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM storage.objects AS object
      WHERE object.bucket_id = 'blood-drive-thumbnails'
        AND object.name = object_path
    ) THEN
      RAISE EXCEPTION 'drive_thumbnail_not_found';
    END IF;
  END IF;

  UPDATE public.blood_drives
  SET
    approval = 'approved'::public.drive_approval,
    reviewed_by = acting_user,
    photo_path = COALESCE(p_photo_path, drive.photo_path)
  WHERE id = p_drive_id
  RETURNING * INTO resulting_drive;

  INSERT INTO public.activity_events (
    kind,
    actor_id,
    subject_id,
    actor_alias_snapshot,
    summary,
    metadata
  )
  VALUES (
    'drive_update'::public.activity_kind,
    acting_user,
    drive.proposed_by,
    acting_alias,
    format('Approved the drive "%s"', drive.title),
    jsonb_build_object(
      'drive_id', drive.id,
      'transition', 'approve',
      'approval_from', drive.approval,
      'approval_to', resulting_drive.approval,
      'thumbnail_attached', p_photo_path IS NOT NULL
    )
  );

  RETURN resulting_drive;
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.approve_drive_with_thumbnail(uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.approve_drive_with_thumbnail(uuid, text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
