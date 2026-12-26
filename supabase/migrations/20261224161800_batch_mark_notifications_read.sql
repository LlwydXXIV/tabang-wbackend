create or replace function public.mark_notifications_read(p_notification_ids uuid[])
returns integer
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_rows integer;
begin
  if auth.uid() is null then
    raise exception 'not_authenticated';
  end if;
  update public.notifications
  set read_at = coalesce(read_at, now())
  where user_id = auth.uid()
    and id = any(coalesce(p_notification_ids, '{}'::uuid[]))
    and read_at is null;
  get diagnostics v_rows = row_count;
  return v_rows;
end;
$function$;
revoke all on function public.mark_notifications_read(uuid[]) from public, anon;
grant execute on function public.mark_notifications_read(uuid[]) to authenticated;
