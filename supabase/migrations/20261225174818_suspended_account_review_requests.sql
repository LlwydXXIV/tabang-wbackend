-- Let a suspended member request a review from active chapter staff/admins.
-- A short cooldown prevents repeated button presses from flooding notifications.

CREATE OR REPLACE FUNCTION public.request_suspension_review(
  p_message text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user public.profiles;
  v_name text;
  v_message text := nullif(btrim(coalesce(p_message, '')), '');
  v_recipients integer := 0;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF length(coalesce(v_message, '')) > 1000 THEN
    RAISE EXCEPTION 'review_message_too_long';
  END IF;

  SELECT profile.*
  INTO v_user
  FROM public.profiles AS profile
  WHERE profile.id = auth.uid()
    AND profile.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'profile_not_found';
  END IF;
  IF v_user.status <> 'suspended'::public.account_status THEN
    RAISE EXCEPTION 'account_not_suspended';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.notifications AS notification
    WHERE notification.entity_table = 'profiles'
      AND notification.entity_id = v_user.id
      AND notification.title = 'Suspension review requested'
      AND notification.created_at > now() - interval '24 hours'
  ) THEN
    RETURN true;
  END IF;

  v_name := coalesce(
    nullif(btrim(v_user.full_name), ''),
    nullif(btrim(v_user.alias), ''),
    'Suspended member'
  );

  INSERT INTO public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  )
  SELECT
    staff.id,
    'system'::public.notification_kind,
    'Suspension review requested',
    left(
      v_name || ' (@' || v_user.alias ||
      ') requested a review of their suspended account. ' ||
      'Recorded suspension reason: ' ||
      coalesce(nullif(btrim(v_user.suspension_reason), ''), 'No reason recorded.') ||
      CASE WHEN v_message IS NULL THEN ''
        ELSE ' Member message: ' || v_message END,
      1000
    ),
    'profiles',
    v_user.id
  FROM public.profiles AS staff
  WHERE staff.role IN (
      'staff'::public.user_role,
      'admin'::public.user_role
    )
    AND staff.status <> 'suspended'::public.account_status
    AND staff.deleted_at IS NULL
    AND (
      v_user.role IN (
        'user'::public.user_role,
        'donor'::public.user_role,
        'recipient'::public.user_role
      )
      OR staff.role = 'admin'::public.user_role
    );

  GET DIAGNOSTICS v_recipients = ROW_COUNT;
  RETURN v_recipients > 0;
END;
$function$;

ALTER FUNCTION public.request_suspension_review(text) OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.request_suspension_review(text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.request_suspension_review(text)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
