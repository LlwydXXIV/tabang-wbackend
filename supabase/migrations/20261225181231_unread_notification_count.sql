CREATE OR REPLACE FUNCTION public.unread_notification_count()
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT count(*)::integer
  FROM public.notifications AS notification
  WHERE notification.user_id = auth.uid()
    AND notification.read_at IS NULL
$function$;

ALTER FUNCTION public.unread_notification_count() OWNER TO postgres;
REVOKE ALL PRIVILEGES ON FUNCTION public.unread_notification_count()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unread_notification_count()
  TO authenticated;

NOTIFY pgrst, 'reload schema';
