-- Split the authenticated map projection from staff-only donor details.
-- Run only after migration 002 has committed: it adds the enum value used here.

CREATE TABLE IF NOT EXISTS public.donor_directory_public (
  user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  blood_type public.blood_type NOT NULL,
  barangay text
);

DO $policy_cleanup$
DECLARE
  policy_row record;
BEGIN
  FOR policy_row IN
    SELECT tablename, policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename IN ('donor_directory', 'donor_directory_public')
  LOOP
    EXECUTE format(
      'DROP POLICY %I ON public.%I',
      policy_row.policyname,
      policy_row.tablename
    );
  END LOOP;
END;
$policy_cleanup$;

-- Remove fields from any earlier, broader version of the projection. This is
-- intentionally explicit so a rerun cannot leave eligibility or history data
-- exposed just because the table already existed.
ALTER TABLE public.donor_directory_public
  DROP COLUMN IF EXISTS public_handle,
  DROP COLUMN IF EXISTS is_available,
  DROP COLUMN IF EXISTS is_eligible,
  DROP COLUMN IF EXISTS eligibility_blocker,
  DROP COLUMN IF EXISTS eligible_from,
  DROP COLUMN IF EXISTS days_remaining,
  DROP COLUMN IF EXISTS eligibility_reason,
  DROP COLUMN IF EXISTS account_status,
  DROP COLUMN IF EXISTS blood_card_verified,
  DROP COLUMN IF EXISTS last_donation_date,
  DROP COLUMN IF EXISTS last_donation_component,
  DROP COLUMN IF EXISTS total_donations,
  DROP COLUMN IF EXISTS last_active_at,
  DROP COLUMN IF EXISTS updated_at;

ALTER TABLE public.donor_directory_public ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.donor_directory ENABLE ROW LEVEL SECURITY;

CREATE POLICY donor_directory_public_read
  ON public.donor_directory_public
  FOR SELECT
  TO authenticated
  USING (auth.uid() IS NOT NULL);

REVOKE ALL PRIVILEGES ON TABLE public.donor_directory
  FROM PUBLIC, anon, authenticated;
REVOKE SELECT (
  user_id, public_handle, blood_type, barangay, account_status,
  blood_card_verified, is_available, last_donation_date,
  last_donation_component, total_donations, last_active_at,
  is_eligible, eligibility_blocker, eligible_from, days_remaining,
  eligibility_reason, updated_at
) ON TABLE public.donor_directory
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.donor_directory TO authenticated;

CREATE POLICY donor_directory_staff_read
  ON public.donor_directory
  FOR SELECT
  TO authenticated
  USING (public.is_staff());

REVOKE ALL PRIVILEGES ON TABLE public.donor_directory_public
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.donor_directory_public
  TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.refresh_donor_directory(p_user uuid DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  DELETE FROM public.donor_directory AS d
  WHERE (p_user IS NULL OR d.user_id = p_user)
    AND NOT EXISTS (
      SELECT 1
      FROM public.profiles AS p
      WHERE p.id = d.user_id
        AND p.role = 'donor'
        AND p.deleted_at IS NULL
    );

  WITH settings AS (
    SELECT
      COALESCE((SELECT min_age FROM public.chapter_settings WHERE id = 1), 18)
        AS min_age,
      COALESCE((SELECT max_age FROM public.chapter_settings WHERE id = 1), 65)
        AS max_age,
      COALESCE((SELECT min_weight_kg FROM public.chapter_settings WHERE id = 1), 50)
        AS min_weight_kg,
      COALESCE((SELECT away_after_days FROM public.chapter_settings WHERE id = 1), 30)
        AS away_after_days,
      COALESCE((SELECT default_cooldown_days FROM public.chapter_settings WHERE id = 1), 84)
        AS default_cooldown_days
  ),
  source_rows AS (
    SELECT
      p.*,
      COALESCE(bc.cooldown_days, s.default_cooldown_days) AS cooldown_days,
      s.min_age,
      s.max_age,
      s.min_weight_kg,
      s.away_after_days
    FROM public.profiles AS p
    CROSS JOIN settings AS s
    LEFT JOIN public.blood_components AS bc
      ON bc.code = p.last_donation_component
    WHERE p.role = 'donor'
      AND p.deleted_at IS NULL
      AND (p_user IS NULL OR p.id = p_user)
  ),
  evaluated AS (
    SELECT
      source_rows.*,
      CASE
        WHEN status = 'suspended'::public.account_status
          THEN 'suspended'::public.eligibility_blocker
        WHEN status = 'warned'::public.account_status
          THEN 'restricted'::public.eligibility_blocker
        WHEN status <> 'verified'::public.account_status OR NOT blood_card_verified
          THEN 'unverified'::public.eligibility_blocker
        WHEN blood_type IS NULL
          THEN 'no_blood_type'::public.eligibility_blocker
        WHEN birth_date IS NULL
          THEN 'age_missing'::public.eligibility_blocker
        WHEN birth_date > current_date - make_interval(years => min_age)
          THEN 'underage'::public.eligibility_blocker
        WHEN birth_date < current_date - make_interval(years => max_age)
          THEN 'overage'::public.eligibility_blocker
        WHEN weight_kg IS NULL
          THEN 'weight_missing'::public.eligibility_blocker
        WHEN weight_kg < min_weight_kg
          THEN 'underweight'::public.eligibility_blocker
        WHEN NOT is_available
          THEN 'unavailable'::public.eligibility_blocker
        WHEN last_active_at IS NOT NULL
          AND last_active_at <= now() - make_interval(days => away_after_days)
          THEN 'away'::public.eligibility_blocker
        WHEN last_donation_date IS NOT NULL
          AND (last_donation_date + make_interval(days => cooldown_days))::date
              > current_date
          THEN 'cooldown'::public.eligibility_blocker
        ELSE 'none'::public.eligibility_blocker
      END AS blocker,
      CASE
        WHEN last_donation_date IS NULL THEN NULL
        ELSE (last_donation_date + make_interval(days => cooldown_days))::date
      END AS next_eligible_date
    FROM source_rows
  )
  INSERT INTO public.donor_directory (
    user_id, public_handle, blood_type, barangay, account_status,
    blood_card_verified, is_available, last_donation_date,
    last_donation_component, total_donations, last_active_at,
    is_eligible, eligibility_blocker, eligible_from, days_remaining,
    eligibility_reason, updated_at
  )
  SELECT
    id,
    public_handle,
    blood_type,
    CASE WHEN share_barangay THEN barangay ELSE NULL END,
    status,
    blood_card_verified,
    is_available,
    last_donation_date,
    last_donation_component,
    total_donations,
    last_active_at,
    blocker = 'none'::public.eligibility_blocker,
    blocker,
    next_eligible_date,
    GREATEST(COALESCE(next_eligible_date - current_date, 0), 0),
    CASE blocker
      WHEN 'none'::public.eligibility_blocker THEN 'Eligible'
      WHEN 'cooldown'::public.eligibility_blocker THEN 'Within donation cooldown'
      WHEN 'underage'::public.eligibility_blocker THEN 'Below minimum age'
      WHEN 'overage'::public.eligibility_blocker THEN 'Above maximum age'
      WHEN 'underweight'::public.eligibility_blocker THEN 'Below minimum weight'
      WHEN 'weight_missing'::public.eligibility_blocker THEN 'Weight not recorded'
      WHEN 'suspended'::public.eligibility_blocker THEN 'Account suspended'
      WHEN 'unverified'::public.eligibility_blocker THEN 'Blood card not verified'
      WHEN 'unavailable'::public.eligibility_blocker THEN 'Marked unavailable'
      WHEN 'away'::public.eligibility_blocker THEN 'Away from the app'
      WHEN 'no_blood_type'::public.eligibility_blocker THEN 'Blood type not recorded'
      WHEN 'age_missing'::public.eligibility_blocker THEN 'Birth date not recorded'
      WHEN 'restricted'::public.eligibility_blocker THEN 'Account restricted'
    END,
    now()
  FROM evaluated
  ON CONFLICT (user_id) DO UPDATE SET
    public_handle = EXCLUDED.public_handle,
    blood_type = EXCLUDED.blood_type,
    barangay = EXCLUDED.barangay,
    account_status = EXCLUDED.account_status,
    blood_card_verified = EXCLUDED.blood_card_verified,
    is_available = EXCLUDED.is_available,
    last_donation_date = EXCLUDED.last_donation_date,
    last_donation_component = EXCLUDED.last_donation_component,
    total_donations = EXCLUDED.total_donations,
    last_active_at = EXCLUDED.last_active_at,
    is_eligible = EXCLUDED.is_eligible,
    eligibility_blocker = EXCLUDED.eligibility_blocker,
    eligible_from = EXCLUDED.eligible_from,
    days_remaining = EXCLUDED.days_remaining,
    eligibility_reason = EXCLUDED.eligibility_reason,
    updated_at = now();

  DELETE FROM public.donor_directory_public AS d
  WHERE (p_user IS NULL OR d.user_id = p_user)
    AND NOT EXISTS (
      SELECT 1
      FROM public.donor_directory AS internal
      WHERE internal.user_id = d.user_id
        AND internal.is_eligible
    );

  INSERT INTO public.donor_directory_public AS existing (
    user_id, blood_type, barangay
  )
  SELECT
    user_id, blood_type, barangay
  FROM public.donor_directory
  WHERE is_eligible
    AND (p_user IS NULL OR user_id = p_user)
  ON CONFLICT (user_id) DO UPDATE SET
    blood_type = EXCLUDED.blood_type,
    barangay = EXCLUDED.barangay
  WHERE (
    existing.blood_type,
    existing.barangay
  ) IS DISTINCT FROM (
    EXCLUDED.blood_type,
    EXCLUDED.barangay
  );
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.refresh_donor_directory(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE VIEW public.barangay_stats
WITH (security_invoker = true)
AS
SELECT
  b.name AS barangay,
  COALESCE(d.donation_count, 0) AS donation_count,
  COALESCE(c.donor_count, 0) AS donor_count
FROM public.barangays AS b
LEFT JOIN (
  SELECT p.barangay, count(*)::integer AS donation_count
  FROM public.donations AS dn
  JOIN public.profiles AS p ON p.id = dn.donor_id
  GROUP BY p.barangay
) AS d ON d.barangay = b.name
LEFT JOIN (
  SELECT dp.barangay, count(*)::integer AS donor_count
  FROM public.donor_directory_public AS dp
  WHERE dp.barangay IS NOT NULL
  GROUP BY dp.barangay
) AS c ON c.barangay = b.name
WHERE COALESCE(c.donor_count, 0) > 0;

CREATE OR REPLACE VIEW public.donor_counts_by_barangay
WITH (security_invoker = true)
AS
SELECT barangay, count(*)::integer AS donor_count
FROM public.donor_directory_public
WHERE barangay IS NOT NULL
GROUP BY barangay;

SELECT public.refresh_donor_directory(NULL);

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
DO $cron$
DECLARE
  existing_job_id bigint;
BEGIN
  FOR existing_job_id IN
    SELECT jobid
    FROM cron.job
    WHERE jobname = 'tabang-refresh-donor-directory-daily'
      AND username = current_user
  LOOP
    PERFORM cron.unschedule(existing_job_id);
  END LOOP;

  PERFORM cron.schedule(
    'tabang-refresh-donor-directory-daily',
    '5 0 * * *',
    'SELECT public.refresh_donor_directory(NULL);'
  );
END;
$cron$;

DO $publication$
BEGIN
  -- Remove the private donor directory from Realtime.
  IF EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'donor_directory'
  ) THEN
    EXECUTE 'ALTER PUBLICATION supabase_realtime DROP TABLE public.donor_directory';
  END IF;

  -- Add the safe public projection without replacing other tables.
  IF NOT EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'donor_directory_public'
  ) THEN
    EXECUTE 'ALTER PUBLICATION supabase_realtime ADD TABLE public.donor_directory_public';
  END IF;
END;
$publication$;
