-- Expired stock may only transition into the explicit expired state.
-- Once expired, a blood unit cannot be reclassified or made usable again.

CREATE OR REPLACE FUNCTION public.guard_expired_blood_unit_status()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF OLD.expires_on <= now()
     AND NEW.status IS DISTINCT FROM OLD.status
     AND NEW.status <> 'expired'::public.unit_status
  THEN
    RAISE EXCEPTION 'unit_expired';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.guard_expired_blood_unit_status()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS blood_units_lock_expired_status
  ON public.blood_units;
CREATE TRIGGER blood_units_lock_expired_status
BEFORE UPDATE OF status
ON public.blood_units
FOR EACH ROW
EXECUTE FUNCTION public.guard_expired_blood_unit_status();

NOTIFY pgrst, 'reload schema';
