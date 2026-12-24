begin;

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
      from public.profiles viewer
      where viewer.id = auth.uid()
        and viewer.deleted_at is null
        and viewer.status <> 'suspended'::public.account_status
    )
    and exists (
      select 1
      from public.profiles target
      where target.id = p_user_id
        and target.deleted_at is null
        and target.status <> 'suspended'::public.account_status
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

commit;
