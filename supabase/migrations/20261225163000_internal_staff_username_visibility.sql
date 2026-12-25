-- Internal chapter workspaces show staff/admin usernames to other active
-- staff/admin accounts. Public community surfaces continue using the member's
-- public identity preference.

CREATE OR REPLACE VIEW public.chat_directory_public AS
SELECT
  profile.id AS user_id,
  CASE
    WHEN public.is_staff()
      AND profile.role IN (
        'staff'::public.user_role,
        'admin'::public.user_role
      )
      THEN coalesce(
        nullif(pg_catalog.btrim(profile.alias), ''),
        profile.public_handle
      )
    WHEN profile.show_real_name THEN coalesce(
      nullif(pg_catalog.btrim(profile.full_name), ''),
      profile.public_handle
    )
    ELSE profile.public_handle
  END AS alias,
  profile.role,
  CASE
    WHEN profile.share_barangay THEN profile.barangay
    ELSE NULL::text
  END AS barangay,
  profile.photo_path
FROM public.profiles AS profile
WHERE profile.deleted_at IS NULL
  AND profile.status <> 'suspended'::public.account_status
  AND profile.id <> auth.uid()
  AND NOT EXISTS (
    SELECT 1
    FROM public.user_blocks AS block
    WHERE block.lifted_at IS NULL
      AND (
        (block.blocker_id = auth.uid() AND block.blocked_id = profile.id)
        OR (block.blocker_id = profile.id AND block.blocked_id = auth.uid())
      )
  );

NOTIFY pgrst, 'reload schema';
