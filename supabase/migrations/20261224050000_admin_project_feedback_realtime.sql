-- Publish project feedback changes for the administrator-only inbox.
-- The table's SELECT policy continues to restrict delivery to system admins.
do $$
begin
  if exists (
    select 1
    from pg_publication
    where pubname = 'supabase_realtime'
  ) and not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'project_feedback'
  ) then
    alter publication supabase_realtime
      add table public.project_feedback;
  end if;
end;
$$;
