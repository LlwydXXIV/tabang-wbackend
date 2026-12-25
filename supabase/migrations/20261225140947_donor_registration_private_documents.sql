-- Private identity documents for donor registration. Only the required identity
-- document is uploaded; screening, medical examination and blood typing remain
-- in-person chapter activities, not digital attachments.

insert into storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
) values (
  'donor-registration-documents',
  'donor-registration-documents',
  false,
  8388608,
  array['application/pdf','image/jpeg','image/png']::text[]
)
on conflict (id) do update set
  public = false,
  file_size_limit = 8388608,
  allowed_mime_types = excluded.allowed_mime_types;

create table if not exists public.donor_registration_documents (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  document_kind text not null check (document_kind in ('government_id','prc_donor_card')),
  file_name text not null check (length(btrim(file_name)) between 1 and 255),
  storage_path text not null unique,
  mime_type text not null check (mime_type in ('application/pdf','image/jpeg','image/png')),
  size_bytes integer not null check (size_bytes > 0 and size_bytes <= 8388608),
  uploaded_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, document_kind)
);

alter table public.donor_registration_documents enable row level security;

drop policy if exists donor_registration_documents_read
  on public.donor_registration_documents;
create policy donor_registration_documents_read
  on public.donor_registration_documents
  for select to authenticated
  using (user_id = auth.uid() or public.is_staff());

drop policy if exists donor_registration_documents_insert
  on public.donor_registration_documents;
create policy donor_registration_documents_insert
  on public.donor_registration_documents
  for insert to authenticated
  with check (
    uploaded_by = auth.uid()
    and (
      public.is_staff()
      or (
        user_id = auth.uid()
        and exists (
          select 1 from public.profiles profile
          where profile.id = auth.uid()
            and profile.deleted_at is null
            and profile.status <> 'suspended'::public.account_status
            and profile.role in ('user'::public.user_role,'recipient'::public.user_role,'donor'::public.user_role)
            and not profile.blood_card_verified
        )
        and not exists (
          select 1 from public.donor_applications application
          where application.user_id = auth.uid()
            and application.cancelled_at is null
            and application.status = 'verified'::public.donor_application_status
        )
      )
    )
  );

drop policy if exists donor_registration_documents_update
  on public.donor_registration_documents;
create policy donor_registration_documents_update
  on public.donor_registration_documents
  for update to authenticated
  using (
    public.is_staff()
    or (
      user_id = auth.uid()
      and not exists (
        select 1 from public.donor_applications application
        where application.user_id = auth.uid()
          and application.cancelled_at is null
          and application.status = 'verified'::public.donor_application_status
      )
    )
  )
  with check (
    uploaded_by = auth.uid()
    and (
      public.is_staff()
      or (
        user_id = auth.uid()
        and not exists (
          select 1 from public.donor_applications application
          where application.user_id = auth.uid()
            and application.cancelled_at is null
            and application.status = 'verified'::public.donor_application_status
        )
      )
    )
  );

drop policy if exists donor_registration_documents_delete
  on public.donor_registration_documents;
create policy donor_registration_documents_delete
  on public.donor_registration_documents
  for delete to authenticated
  using (
    public.is_staff()
    or (
      user_id = auth.uid()
      and not exists (
        select 1 from public.donor_applications application
        where application.user_id = auth.uid()
          and application.cancelled_at is null
          and application.status = 'verified'::public.donor_application_status
      )
    )
  );

drop policy if exists donor_registration_docs_read_storage on storage.objects;
create policy donor_registration_docs_read_storage
  on storage.objects for select to authenticated
  using (
    bucket_id = 'donor-registration-documents'
    and (public.is_staff() or (storage.foldername(name))[1] = auth.uid()::text)
  );

drop policy if exists donor_registration_docs_upload_storage on storage.objects;
create policy donor_registration_docs_upload_storage
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'donor-registration-documents'
    and (
      public.is_staff()
      or (
        (storage.foldername(name))[1] = auth.uid()::text
        and exists (
          select 1 from public.profiles profile
          where profile.id = auth.uid()
            and profile.deleted_at is null
            and profile.status <> 'suspended'::public.account_status
            and profile.role in ('user'::public.user_role,'recipient'::public.user_role,'donor'::public.user_role)
            and not profile.blood_card_verified
        )
        and not exists (
          select 1 from public.donor_applications application
          where application.user_id = auth.uid()
            and application.cancelled_at is null
            and application.status = 'verified'::public.donor_application_status
        )
      )
    )
  );

drop policy if exists donor_registration_docs_update_storage on storage.objects;
create policy donor_registration_docs_update_storage
  on storage.objects for update to authenticated
  using (
    bucket_id = 'donor-registration-documents'
    and (
      public.is_staff()
      or (
        (storage.foldername(name))[1] = auth.uid()::text
        and not exists (
          select 1 from public.donor_applications application
          where application.user_id = auth.uid()
            and application.cancelled_at is null
            and application.status = 'verified'::public.donor_application_status
        )
      )
    )
  )
  with check (
    bucket_id = 'donor-registration-documents'
    and (
      public.is_staff()
      or (
        (storage.foldername(name))[1] = auth.uid()::text
        and not exists (
          select 1 from public.donor_applications application
          where application.user_id = auth.uid()
            and application.cancelled_at is null
            and application.status = 'verified'::public.donor_application_status
        )
      )
    )
  );

drop policy if exists donor_registration_docs_delete_storage on storage.objects;
create policy donor_registration_docs_delete_storage
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'donor-registration-documents'
    and (
      public.is_staff()
      or (
        (storage.foldername(name))[1] = auth.uid()::text
        and not exists (
          select 1 from public.donor_applications application
          where application.user_id = auth.uid()
            and application.cancelled_at is null
            and application.status = 'verified'::public.donor_application_status
        )
      )
    )
  );

create or replace function public.notify_donor_registration_document_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_actor_name text;
  v_subject_name text;
  v_kind_label text;
  v_action text;
begin
  if auth.uid() is null or auth.uid() = new.user_id or not public.is_staff() then
    return new;
  end if;

  select coalesce(nullif(btrim(full_name),''),nullif(btrim(alias),''),'Chapter staff')
  into v_actor_name from public.profiles
  where id = auth.uid() and deleted_at is null;

  select coalesce(nullif(btrim(full_name),''),nullif(btrim(alias),''),'Member')
  into v_subject_name from public.profiles
  where id = new.user_id and deleted_at is null;

  v_kind_label := case new.document_kind
    when 'government_id' then 'government or school ID'
    when 'prc_donor_card' then 'PRC donor card'
    else 'registration document'
  end;
  v_action := case when tg_op = 'INSERT' then 'uploaded' else 'replaced' end;

  insert into public.activity_events (
    kind, actor_id, subject_id, actor_alias_snapshot,
    subject_alias_snapshot, summary, metadata
  ) values (
    'application'::public.activity_kind,
    auth.uid(), new.user_id, v_actor_name, v_subject_name,
    v_action || ' ' || v_kind_label || ' for ' || v_subject_name,
    jsonb_build_object('action','donor_registration_document_' || v_action,
      'document_kind',new.document_kind,'document_id',new.id)
  );

  insert into public.notifications (
    user_id, kind, title, body, entity_table, entity_id
  ) values (
    new.user_id,
    'application'::public.notification_kind,
    'Donor registration document updated',
    v_actor_name || ' ' || v_action || ' your ' || v_kind_label ||
      '. Open Donor Hub to review your registration.',
    'donor_applications',
    (select application.id from public.donor_applications application
     where application.user_id = new.user_id and application.cancelled_at is null
     order by application.submitted_at desc limit 1)
  );
  return new;
end;
$function$;

revoke all on function public.notify_donor_registration_document_change()
  from public, anon, authenticated;

drop trigger if exists donor_registration_documents_notify_owner
  on public.donor_registration_documents;
create trigger donor_registration_documents_notify_owner
after insert or update on public.donor_registration_documents
for each row execute function public.notify_donor_registration_document_change();
