begin;

-- Keep the separate administrator System Reports & Issues reporter ID in
-- sync if an account is reassigned to another role and receives a new handle.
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

  update public.project_feedback
  set reporter_public_handle = new.public_handle
  where reporter_id = new.id;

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
