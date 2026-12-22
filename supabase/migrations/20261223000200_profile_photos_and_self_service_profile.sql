insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "avatars_public_read" on storage.objects;
create policy "avatars_public_read"
on storage.objects for select
to public
using (bucket_id = 'avatars');

drop policy if exists "avatars_insert_own" on storage.objects;
create policy "avatars_insert_own"
on storage.objects for insert
to authenticated
with check (
  bucket_id = 'avatars'
  and auth.uid() is not null
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "avatars_update_own" on storage.objects;
create policy "avatars_update_own"
on storage.objects for update
to authenticated
using (
  bucket_id = 'avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
)
with check (
  bucket_id = 'avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "avatars_delete_own" on storage.objects;
create policy "avatars_delete_own"
on storage.objects for delete
to authenticated
using (
  bucket_id = 'avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

create or replace function public.update_own_profile(
  p_first_name text default null,
  p_middle_name text default null,
  p_last_name text default null,
  p_phone text default null,
  p_share_barangay boolean default null,
  p_notify_requests boolean default null,
  p_notify_chat boolean default null,
  p_notify_news boolean default null,
  p_photo_path text default null,
  p_alias text default null,
  p_barangay text default null,
  p_blood_type text default null,
  p_weight_kg numeric default null
)
returns public.profiles
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  p public.profiles;
  v_blood_type_changed boolean := false;
begin
  if auth.uid() is null then
    raise exception 'not_authenticated';
  end if;

  if p_photo_path is not null
     and p_photo_path not like auth.uid()::text || '/%'
     and p_photo_path not like 'assets/images/avatars/%' then
    raise exception 'invalid_photo_path';
  end if;

  if p_alias is not null and length(btrim(p_alias)) < 2 then
    raise exception 'invalid_alias';
  end if;

  if p_weight_kg is not null and (p_weight_kg < 20 or p_weight_kg > 300) then
    raise exception 'invalid_weight';
  end if;

  select (p_blood_type is not null and p_blood_type is distinct from blood_type)
    into v_blood_type_changed
  from public.profiles
  where id = auth.uid();

  update public.profiles
  set first_name = coalesce(nullif(btrim(p_first_name), ''), first_name),
      middle_name = case
        when p_middle_name is null then middle_name
        when btrim(p_middle_name) = '' then null
        else btrim(p_middle_name)
      end,
      last_name = coalesce(nullif(btrim(p_last_name), ''), last_name),
      alias = coalesce(nullif(btrim(p_alias), ''), alias),
      phone = coalesce(p_phone, phone),
      barangay = coalesce(nullif(btrim(p_barangay), ''), barangay),
      blood_type = coalesce(p_blood_type, blood_type),
      weight_kg = coalesce(p_weight_kg, weight_kg),
      share_barangay = coalesce(p_share_barangay, share_barangay),
      notify_requests = coalesce(p_notify_requests, notify_requests),
      notify_chat = coalesce(p_notify_chat, notify_chat),
      notify_news = coalesce(p_notify_news, notify_news),
      photo_path = coalesce(p_photo_path, photo_path),
      blood_card_verified = case when v_blood_type_changed then false else blood_card_verified end,
      status = case when v_blood_type_changed then 'unverified' else status end
  where id = auth.uid()
  returning * into p;

  if p.id is null then
    raise exception 'profile_not_found';
  end if;

  insert into public.activity_events (kind, actor_id, subject_id, summary)
  values ('profile', auth.uid(), auth.uid(), 'Updated their profile');

  return p;
end;
$function$;

revoke all on function public.update_own_profile(text,text,text,text,boolean,boolean,boolean,boolean,text,text,text,text,numeric) from public, anon;
grant execute on function public.update_own_profile(text,text,text,text,boolean,boolean,boolean,boolean,text,text,text,text,numeric) to authenticated;
