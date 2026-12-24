begin;

-- These checks only establish that the caller is authenticated. Wrapping
-- auth.uid() in a scalar SELECT lets Postgres evaluate it once per statement
-- instead of repeatedly for every row, without changing the permitted users.
drop policy if exists donor_directory_public_read
  on public.donor_directory_public;
create policy donor_directory_public_read
  on public.donor_directory_public
  for select
  to authenticated
  using ((select auth.uid()) is not null);

drop policy if exists facilities_read
  on public.facilities;
create policy facilities_read
  on public.facilities
  for select
  to public
  using ((select auth.uid()) is not null);

commit;
