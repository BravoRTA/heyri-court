-- 10: 회원 '임원' 표기
alter table public.members add column if not exists is_officer boolean not null default false;
grant select (is_officer) on public.members to authenticated;
create or replace function public.admin_set_officer(p_member_id integer, p_flag boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  update public.members set is_officer = p_flag where id = p_member_id;
end $$;
revoke all on function public.admin_set_officer(integer, boolean) from public, anon;
grant execute on function public.admin_set_officer(integer, boolean) to authenticated;
