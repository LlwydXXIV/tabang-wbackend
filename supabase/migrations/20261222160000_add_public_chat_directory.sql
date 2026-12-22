-- A narrow recipient picker projection for authenticated messaging.
-- Ordinary users cannot select other rows from profiles (profiles_select_own).
-- This view intentionally runs with its owner privileges, but exposes only
-- the public alias, role, optional shared barangay and avatar path. It never
-- returns email, legal name, phone, health information or deleted accounts.

create or replace view public.chat_directory_public
with (security_barrier = true, security_invoker = false)
as
select
  p.id as user_id,
  p.alias,
  p.role,
  case when p.share_barangay then p.barangay else null end as barangay,
  p.photo_path
from public.profiles as p
where p.deleted_at is null
  and p.status <> 'suspended'::public.account_status
  and p.id <> auth.uid();

revoke all privileges on table public.chat_directory_public
  from public, anon, authenticated, service_role;

grant select on table public.chat_directory_public to authenticated;

comment on view public.chat_directory_public is
  'Safe authenticated directory for starting direct conversations; contains no legal name, email, phone or health data.';
