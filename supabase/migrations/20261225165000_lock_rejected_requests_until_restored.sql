-- A rejected request remains read-only until the explicit restore RPC
-- changes its status back to pending_review. No request details can be edited
-- in the same update that restores it.

CREATE OR REPLACE FUNCTION public.guard_rejected_request_read_only()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF OLD.status = 'rejected'::public.request_status THEN
    IF NEW.status NOT IN (
      'rejected'::public.request_status,
      'pending_review'::public.request_status
    ) THEN
      RAISE EXCEPTION 'request_rejected_read_only';
    END IF;

    IF NEW.status = 'rejected'::public.request_status
       AND (to_jsonb(NEW) - 'updated_at')
           IS DISTINCT FROM (to_jsonb(OLD) - 'updated_at')
    THEN
      RAISE EXCEPTION 'request_rejected_read_only';
    END IF;

    IF NEW.status = 'pending_review'::public.request_status
       AND (to_jsonb(NEW) - 'status' - 'updated_at' - 'reviewed_by' - 'review_note')
           IS DISTINCT FROM
           (to_jsonb(OLD) - 'status' - 'updated_at' - 'reviewed_by' - 'review_note')
    THEN
      RAISE EXCEPTION 'request_rejected_read_only';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL PRIVILEGES
  ON FUNCTION public.guard_rejected_request_read_only()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS requests_rejected_read_only
  ON public.requests;
CREATE TRIGGER requests_rejected_read_only
BEFORE UPDATE
ON public.requests
FOR EACH ROW
EXECUTE FUNCTION public.guard_rejected_request_read_only();

NOTIFY pgrst, 'reload schema';
