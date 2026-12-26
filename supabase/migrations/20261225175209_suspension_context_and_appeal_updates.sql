-- Let a suspended account see its own report and warning details, and let
-- a newer appeal update the existing moderation alert instead of being lost
-- behind the 24-hour notification cooldown.

CREATE OR REPLACE FUNCTION public.my_suspension_context()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_context jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT coalesce(
    jsonb_agg(to_jsonb(context_row) ORDER BY context_row.created_at DESC),
    '[]'::jsonb
  )
  INTO v_context
  FROM (
    SELECT
      'report'::text AS type,
      report.reason,
      report.details,
      report.created_at,
      report.status::text AS status,
      NULL::integer AS level
    FROM public.user_reports AS report
    WHERE report.reported_user_id = v_user_id

    UNION ALL

    SELECT
      'warning'::text AS type,
      'Account warning'::text AS reason,
      warning.message AS details,
      warning.issued_at AS created_at,
      NULL::text AS status,
      warning.level
    FROM public.account_warnings AS warning
    WHERE warning.user_id = v_user_id
      AND warning.revoked_at IS NULL
  ) AS context_row;

  RETURN v_context;
END;
$function$;

ALTER FUNCTION public.my_suspension_context() OWNER TO postgres;
REVOKE ALL PRIVILEGES
  ON FUNCTION public.my_suspension_context()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE
  ON FUNCTION public.my_suspension_context()
  TO authenticated;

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
  v_body text;
  v_recipients integer := 0;
  v_inserted integer := 0;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF length(coalesce(v_message, '')) > 1000 THEN
    RAISE EXCEPTION 'review_message_too_long';
  END IF;
  IF length(coalesce(v_message, '')) < 10 THEN
    RAISE EXCEPTION 'review_message_too_short';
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

  v_name := coalesce(
    nullif(btrim(v_user.full_name), ''),
    nullif(btrim(v_user.alias), ''),
    'Suspended member'
  );
  v_body := left(
    v_name || ' (@' || v_user.alias ||
    ') requested a review of their suspended account. ' ||
    'Recorded suspension reason: ' ||
    coalesce(nullif(btrim(v_user.suspension_reason), ''), 'No reason recorded.') ||
    ' Member message: ' || v_message,
    1000
  );

  -- When the member edits and resends their appeal within the cooldown,
  -- update the existing alert for each eligible reviewer.
  UPDATE public.notifications AS notification
  SET body = v_body,
      read_at = NULL,
      created_at = now()
  WHERE notification.entity_table = 'profiles'
    AND notification.entity_id = v_user.id
    AND notification.title = 'Suspension review requested'
    AND notification.created_at > now() - interval '24 hours'
    AND notification.user_id IN (
      SELECT staff.id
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
        )
    );
  GET DIAGNOSTICS v_recipients = ROW_COUNT;

  -- Insert only for reviewers who do not already have a recent alert.
  INSERT INTO public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  )
  SELECT
    staff.id,
    'system'::public.notification_kind,
    'Suspension review requested',
    v_body,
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
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.notifications AS notification
      WHERE notification.user_id = staff.id
        AND notification.entity_table = 'profiles'
        AND notification.entity_id = v_user.id
        AND notification.title = 'Suspension review requested'
        AND notification.created_at > now() - interval '24 hours'
    );
  GET DIAGNOSTICS v_inserted = ROW_COUNT;
  v_recipients := v_recipients + v_inserted;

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
