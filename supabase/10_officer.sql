-- 10: 회원 임원 직책 (회장·부회장·총무·경기이사)
alter table public.members add column if not exists officer_role text;
alter table public.members drop constraint if exists members_officer_role_chk;
alter table public.members add constraint members_officer_role_chk check (officer_role is null or officer_role in ('회장','부회장','총무','경기이사'));
grant select (officer_role) on public.members to authenticated;
drop function if exists public.admin_set_officer(integer, boolean);
alter table public.members drop column if exists is_officer;
create or replace function public.admin_set_officer_role(p_member_id integer, p_role text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  update public.members set officer_role = nullif(p_role,'') where id = p_member_id;
end $$;
revoke all on function public.admin_set_officer_role(integer, text) from public, anon;
grant execute on function public.admin_set_officer_role(integer, text) to authenticated;
