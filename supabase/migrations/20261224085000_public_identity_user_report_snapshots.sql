begin;

-- Moderation reports must identify the reporter by stable account ID, even
-- when the reporter opts into showing their real name on public surfaces.
-- The reported account's snapshot follows that account's public-name choice.
create or replace function public.trg_enrich_report_aliases()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
begin
  select p.public_handle
  into new.reporter_alias_snapshot
  from public.profiles p
  where p.id = new.reporter_id;

  select case
    when p.show_real_name then coalesce(
      nullif(btrim(p.full_name), ''),
      p.public_handle
    )
    else p.public_handle
  end
  into new.reported_alias_snapshot
  from public.profiles p
  where p.id = new.reported_user_id;

  new.reporter_alias_snapshot := coalesce(
    new.reporter_alias_snapshot,
    'TABANG member'
  );
  new.reported_alias_snapshot := coalesce(
    new.reported_alias_snapshot,
    'TABANG member'
  );
  return new;
end;
$function$;

revoke all on function public.trg_enrich_report_aliases()
  from public, anon, authenticated;

-- Existing reports are corrected too, rather than only future submissions.
update public.user_reports ur
set reporter_alias_snapshot = reporter.public_handle,
    reported_alias_snapshot = case
      when reported.show_real_name then coalesce(
        nullif(btrim(reported.full_name), ''),
        reported.public_handle
      )
      else reported.public_handle
    end
from public.profiles reporter,
     public.profiles reported
where reporter.id = ur.reporter_id
  and reported.id = ur.reported_user_id;

-- Keep user-report snapshots in sync when either account changes its public
-- identity preference or role handle. The reporter is always the stable ID.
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

  update public.chat_directory_public
  set alias = v_display_name,
      role = new.role,
      barangay = case when new.share_barangay then new.barangay else null::text end,
      photo_path = new.photo_path
  where user_id = new.id
    and new.deleted_at is null
    and new.status <> 'suspended'::public.account_status;

  update public.chat_thread_members m
  set alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    else v_display_name
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.user_id = new.id;

  update public.chat_messages m
  set sender_alias_snapshot = case
    when t.group_name = 'FAQ & Needs' then new.public_handle
    else v_display_name
  end
  from public.chat_threads t
  where m.thread_id = t.id
    and m.sender_id = new.id
    and m.sent_as_chapter is not true;

  update public.request_responses
  set donor_handle_snapshot = v_display_name
  where donor_id = new.id;

  update public.user_reports
  set reporter_alias_snapshot = case
        when reporter_id = new.id then new.public_handle
        else reporter_alias_snapshot
      end,
      reported_alias_snapshot = case
        when reported_user_id = new.id then v_display_name
        else reported_alias_snapshot
      end
  where reporter_id = new.id
     or reported_user_id = new.id;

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

revoke all on function public.sync_public_identity_projections()
  from public, anon, authenticated;

commit;
