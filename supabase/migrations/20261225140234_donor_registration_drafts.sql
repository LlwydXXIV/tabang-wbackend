-- Store incomplete donor-registration form data so an applicant can leave
-- and continue later without submitting an incomplete application.

create table if not exists public.donor_registration_drafts (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  form_data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  constraint donor_registration_drafts_form_object
    check (jsonb_typeof(form_data) = 'object')
);

alter table public.donor_registration_drafts enable row level security;

drop policy if exists donor_registration_drafts_read_own
  on public.donor_registration_drafts;
create policy donor_registration_drafts_read_own
  on public.donor_registration_drafts
  for select to authenticated
  using (user_id = auth.uid());

create or replace function public.get_donor_registration_draft()
returns jsonb
language sql
stable
security definer
set search_path = public, pg_temp
as $function$
  select draft.form_data
  from public.donor_registration_drafts draft
  join public.profiles profile on profile.id = draft.user_id
  where draft.user_id = auth.uid()
    and profile.deleted_at is null
    and profile.status <> 'suspended'::public.account_status
  limit 1;
$function$;

create or replace function public.save_donor_registration_draft(p_form_data jsonb)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if jsonb_typeof(p_form_data) <> 'object'
     or octet_length(p_form_data::text) > 32768 then
    raise exception 'invalid_donor_registration_draft';
  end if;
  if not exists (
    select 1 from public.profiles
    where id = auth.uid()
      and deleted_at is null
      and status <> 'suspended'::public.account_status
      and role in (
        'user'::public.user_role,
        'recipient'::public.user_role,
        'donor'::public.user_role
      )
  ) then
    raise exception 'donor_registration_not_allowed';
  end if;

  insert into public.donor_registration_drafts(user_id, form_data, updated_at)
  values (auth.uid(), p_form_data, now())
  on conflict (user_id) do update
  set form_data = excluded.form_data, updated_at = now();
  return true;
end;
$function$;

create or replace function public.delete_donor_registration_draft()
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  delete from public.donor_registration_drafts where user_id = auth.uid();
  return true;
end;
$function$;

revoke all on function public.get_donor_registration_draft() from public, anon;
revoke all on function public.save_donor_registration_draft(jsonb) from public, anon;
revoke all on function public.delete_donor_registration_draft() from public, anon;
grant execute on function public.get_donor_registration_draft() to authenticated;
grant execute on function public.save_donor_registration_draft(jsonb) to authenticated;
grant execute on function public.delete_donor_registration_draft() to authenticated;
