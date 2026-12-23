-- Share only the selected avatar path in authenticated public directories.
-- The storage bucket remains public-read while writes stay owner-only.

ALTER TABLE public.donor_directory_public
  ADD COLUMN IF NOT EXISTS photo_path text;

-- Backfill eligible donors who already chose an avatar.
UPDATE public.donor_directory_public AS d
SET photo_path = p.photo_path
FROM public.profiles AS p
WHERE p.id = d.user_id
  AND p.deleted_at IS NULL
  AND d.photo_path IS DISTINCT FROM p.photo_path;

-- A donor can become eligible after setting a profile photo. Populate the
-- public projection when refresh_donor_directory inserts their eligible row.
CREATE OR REPLACE FUNCTION public.set_donor_directory_photo_path()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
  SELECT p.photo_path
  INTO NEW.photo_path
  FROM public.profiles AS p
  WHERE p.id = NEW.user_id
    AND p.deleted_at IS NULL;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS donor_directory_public_set_photo_path
  ON public.donor_directory_public;

CREATE TRIGGER donor_directory_public_set_photo_path
BEFORE INSERT ON public.donor_directory_public
FOR EACH ROW
EXECUTE FUNCTION public.set_donor_directory_photo_path();

-- Keep the directory current whenever a user changes their selected avatar.
CREATE OR REPLACE FUNCTION public.sync_profile_photo_to_donor_directory()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
BEGIN
  IF NEW.photo_path IS DISTINCT FROM OLD.photo_path THEN
    UPDATE public.donor_directory_public
    SET photo_path = NEW.photo_path
    WHERE user_id = NEW.id;
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS profiles_sync_donor_directory_photo
  ON public.profiles;

CREATE TRIGGER profiles_sync_donor_directory_photo
AFTER UPDATE OF photo_path ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION public.sync_profile_photo_to_donor_directory();

-- Append photo_path to the existing safe chat projection. Do not expose any
-- legal name, email, phone number, blood type or other private profile data.
CREATE OR REPLACE VIEW public.chat_directory_public
WITH (security_barrier = true, security_invoker = false)
AS
SELECT
  p.id AS user_id,
  p.alias,
  p.role,
  CASE WHEN p.share_barangay THEN p.barangay ELSE NULL END AS barangay,
  p.photo_path
FROM public.profiles AS p
WHERE p.deleted_at IS NULL
  AND p.status <> 'suspended'::public.account_status
  AND p.id <> auth.uid()
  AND NOT EXISTS (
    SELECT 1
    FROM public.user_blocks AS b
    WHERE b.lifted_at IS NULL
      AND (
        (b.blocker_id = auth.uid() AND b.blocked_id = p.id)
        OR (b.blocker_id = p.id AND b.blocked_id = auth.uid())
      )
  );

COMMENT ON VIEW public.chat_directory_public IS
  'Safe authenticated directory for direct messaging; includes public alias, role, optional shared barangay and profile photo path, but no legal name, email, phone or health data.';

GRANT SELECT ON public.chat_directory_public TO authenticated;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.set_donor_directory_photo_path()
  FROM PUBLIC, anon, authenticated;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.sync_profile_photo_to_donor_directory()
  FROM PUBLIC, anon, authenticated;