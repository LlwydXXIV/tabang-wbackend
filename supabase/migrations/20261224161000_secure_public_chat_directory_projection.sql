begin;

-- Replace the owner-executed view with a narrowly scoped projection table.
-- The client can read only public display fields; it never receives access to
-- legal names, email, phone, birth date, weight or donor health information.
drop view if exists public.chat_directory_public;

create table public.chat_directory_public (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  alias text not null,
  role public.user_role not null,
  barangay text,
  photo_path text
);

alter table public.chat_directory_public enable row level security;
revoke all on table public.chat_directory_public from public, anon, authenticated;
grant select on table public.chat_directory_public to authenticated;

create or replace function public.can_view_chat_directory_user(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select
    auth.uid() is not null
    and p_user_id is not null
    and p_user_id <> auth.uid()
    and exists (
      select 1
      from public.profiles p
      where p.id = p_user_id
        and p.deleted_at is null
        and p.status <> 'suspended'::public.account_status
    )
    and not exists (
      select 1
      from public.user_blocks b
      where b.lifted_at is null
        and (
          (b.blocker_id = auth.uid() and b.blocked_id = p_user_id)
          or (b.blocker_id = p_user_id and b.blocked_id = auth.uid())
        )
    );
$function$;

revoke all on function public.can_view_chat_directory_user(uuid)
  from public, anon;
grant execute on function public.can_view_chat_directory_user(uuid)
  to authenticated;

drop policy if exists chat_directory_public_read on public.chat_directory_public;
drop policy if exists chat_directory_public_select on public.chat_directory_public;
create policy chat_directory_public_select
on public.chat_directory_public
for select
to authenticated
using (public.can_view_chat_directory_user(user_id));

-- Backfill only active accounts into the public-safe projection.
insert into public.chat_directory_public (
  user_id, alias, role, barangay, photo_path
)
select
  p.id,
  coalesce(
    case
      when p.show_real_name then nullif(pg_catalog.btrim(p.full_name), '')
      else p.public_handle
    end,
    p.public_handle
  ),
  p.role,
  case when p.share_barangay then p.barangay else null::text end,
  p.photo_path
from public.profiles p
where p.deleted_at is null
  and p.status <> 'suspended'::public.account_status
on conflict (user_id) do update
set alias = excluded.alias,
    role = excluded.role,
    barangay = excluded.barangay,
    photo_path = excluded.photo_path;

-- Keep the projection current when privacy, public handle, role, location
-- sharing, profile photo or account availability changes.
create or replace function public.sync_public_identity_projections()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_display_name text;
begin
  v_display_name := case
    when new.show_real_name then coalesce(
      nullif(pg_catalog.btrim(new.full_name), ''),
      new.public_handle
    )
    else new.public_handle
  end;

  update public.donor_directory_public
  set display_name = v_display_name
  where user_id = new.id;

  update public.chat_thread_members m
  set alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    when new.show_real_name then v_display_name
    else new.public_handle
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.user_id = new.id;

  update public.chat_messages m
  set sender_alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    when new.show_real_name then v_display_name
    else new.public_handle
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.sender_id = new.id
    and m.sent_as_chapter is not true;

  if new.deleted_at is null
     and new.status <> 'suspended'::public.account_status then
    insert into public.chat_directory_public (
      user_id, alias, role, barangay, photo_path
    )
    values (
      new.id,
      v_display_name,
      new.role,
      case when new.share_barangay then new.barangay else null::text end,
      new.photo_path
    )
    on conflict (user_id) do update
    set alias = excluded.alias,
        role = excluded.role,
        barangay = excluded.barangay,
        photo_path = excluded.photo_path;
  else
    delete from public.chat_directory_public
    where user_id = new.id;
  end if;

  return new;
end;
$function$;

drop trigger if exists zz_profiles_sync_public_identity_projections
  on public.profiles;
create trigger zz_profiles_sync_public_identity_projections
after insert or update of
  show_real_name,
  public_handle,
  first_name,
  middle_name,
  last_name,
  role,
  barangay,
  share_barangay,
  photo_path,
  status,
  deleted_at
on public.profiles
for each row
execute function public.sync_public_identity_projections();

commit;
