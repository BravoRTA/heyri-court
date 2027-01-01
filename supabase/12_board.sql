-- 12: 하지석코트 공동 현황판 (4개 클럽)
create table if not exists public.clubs(
  id serial primary key,
  name text not null unique,
  code text not null,
  color text,
  sort int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.clubs enable row level security;
drop policy if exists p_clubs_admin on public.clubs;
create policy p_clubs_admin on public.clubs for all using (public.is_admin()) with check (public.is_admin());

alter table public.blocks add column if not exists club_id integer references public.clubs(id) on delete set null;
alter table public.blocks add column if not exists note text;
alter table public.blocks add column if not exists updated_at timestamptz default now();

insert into public.clubs(name,code,color,sort) values
  ('세컨윈드', upper(substr(md5(random()::text),1,8)), '#2563eb', 1),
  ('현대',     upper(substr(md5(random()::text),1,8)), '#dc2626', 2),
  ('호로하',   upper(substr(md5(random()::text),1,8)), '#7c3aed', 3),
  ('아너스',   upper(substr(md5(random()::text),1,8)), '#0891b2', 4)
on conflict (name) do nothing;

-- 이미 앱에 클럽 이름으로 들어간 표시를 그 클럽 것으로 연결
update public.blocks b set club_id = c.id from public.clubs c where b.club_id is null and b.label = c.name;

create or replace function public._kst_today() returns date language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date $$;

-- 누구나: 기간 현황 (회원 이름 없이 클럽 이름만)
create or replace function public.board_get(p_from date, p_to date)
returns json language sql stable security definer set search_path = public as $$
  select json_build_object(
    'today', public._kst_today(),
    'courts', coalesce((select (data->>'courts')::int from club_settings where id=1),6),
    'senior', (select (data->>'seniorCourt')::int from club_settings where id=1),
    'clubs', (select coalesce(json_agg(json_build_object('id',id,'name',name,'color',color) order by sort,id),'[]') from clubs where active),
    'items', (select coalesce(json_agg(x order by x.date, x.court, x.start),'[]') from (
        select b.id::text id, b.date, b.court, b.start_hour start, b.hours, b.type, b.label club, b.club_id, b.note
          from blocks b where b.date between p_from and p_to and b.type <> 'rain'
        union all
        select null, r.date, r.court, r.start_hour, r.hours, 'home', '헤이리', null, null
          from reservations r where r.status='booked' and r.date between p_from and p_to
      ) x)
  ) where p_to - p_from <= 31
$$;

create or replace function public._board_club(p_club int, p_code text) returns clubs
language plpgsql stable security definer set search_path = public as $$
declare c clubs;
begin
  select * into c from clubs where id = p_club and active and code = upper(trim(coalesce(p_code,'')));
  if c.id is null then raise exception '클럽 코드가 맞지 않아요'; end if;
  return c;
end $$;

create or replace function public.board_check(p_club int, p_code text) returns text
language sql stable security definer set search_path = public as $$ select (public._board_club(p_club,p_code)).name $$;

-- 클럽이 자기 예약 넣기
create or replace function public.board_add(p_club int, p_code text, p_date date, p_courts int[], p_start int, p_hours int,
  p_type text default 'club', p_note text default null)
returns int language plpgsql security definer set search_path = public as $$
declare c clubs; ct int; sr int; cnt int := 0; ob record; e int := p_start + p_hours; t date := public._kst_today();
begin
  c := public._board_club(p_club, p_code);
  if p_date < t - 1 or p_date > t + 45 then raise exception '어제부터 45일 뒤까지만 입력할 수 있어요'; end if;
  if p_start < 6 or p_hours < 1 or e > 22 then raise exception '시간은 06시~22시 사이로 골라 주세요'; end if;
  if p_type not in ('club','joint','monthly') then raise exception '구분이 올바르지 않아요'; end if;
  select (data->>'seniorCourt')::int into sr from club_settings where id=1;
  if p_courts is null or array_length(p_courts,1) is null then raise exception '코트를 골라 주세요'; end if;
  foreach ct in array p_courts loop
    if ct < 1 or ct > 6 then raise exception '코트 번호가 올바르지 않아요'; end if;
    if ct = sr then raise exception '%번은 시니어 고정 코트예요', ct; end if;
    if exists(select 1 from reservations r where r.status='booked' and r.date=p_date and r.court=ct and r.start_hour < e and r.start_hour + r.hours > p_start) then
      raise exception '%번 코트 %시~%시에 헤이리 예약이 있어요', ct, p_start, e; end if;
    select b.label into ob from blocks b where b.date=p_date and b.court=ct and b.type<>'rain' and b.start_hour < e and b.start_hour + b.hours > p_start
      and b.club_id is not null limit 1;
    if found then raise exception '%번 코트 %시~%시에 이미 % 예약이 있어요', ct, p_start, e, ob.label; end if;
    -- 헤이리가 '타 클럽' 등으로 미리 적어 둔 표시는 그 시간만큼 잘라 내고 이 클럽 것으로 바꿈
    for ob in select * from blocks b where b.date=p_date and b.court=ct and b.type<>'rain' and b.club_id is null
        and b.start_hour < e and b.start_hour + b.hours > p_start loop
      delete from blocks where id = ob.id;
      if ob.start_hour < p_start then insert into blocks(date,court,start_hour,hours,type,label,note) values (ob.date,ob.court,ob.start_hour,p_start-ob.start_hour,ob.type,ob.label,ob.note); end if;
      if ob.start_hour + ob.hours > e then insert into blocks(date,court,start_hour,hours,type,label,note) values (ob.date,ob.court,e,ob.start_hour+ob.hours-e,ob.type,ob.label,ob.note); end if;
    end loop;
    insert into blocks(date,court,start_hour,hours,type,label,club_id,note) values (p_date,ct,p_start,p_hours,p_type,c.name,c.id,nullif(trim(coalesce(p_note,'')),''));
    cnt := cnt + 1;
  end loop;
  return cnt;
end $$;

create or replace function public.board_delete(p_club int, p_code text, p_id uuid)
returns int language plpgsql security definer set search_path = public as $$
declare c clubs; n int;
begin
  c := public._board_club(p_club, p_code);
  delete from blocks where id = p_id and club_id = c.id;
  get diagnostics n = row_count;
  if n = 0 then raise exception '우리 클럽 예약만 지울 수 있어요'; end if;
  return n;
end $$;

-- 예약관리자: 클럽·코드 관리
create or replace function public.admin_save_club(p_id int, p_name text, p_active boolean default true)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  if coalesce(trim(p_name),'') = '' then raise exception '클럽 이름을 적어 주세요'; end if;
  if p_id is null then
    insert into clubs(name,code,sort) values (trim(p_name), upper(substr(md5(random()::text),1,8)), (select coalesce(max(sort),0)+1 from clubs));
  else
    update clubs set name = trim(p_name), active = p_active where id = p_id;
  end if;
end $$;
create or replace function public.admin_reset_club_code(p_id int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  update clubs set code = upper(substr(md5(random()::text),1,8)) where id = p_id;
end $$;

revoke all on function public.board_get(date,date), public.board_check(int,text), public.board_add(int,text,date,int[],int,int,text,text), public.board_delete(int,text,uuid) from public;
grant execute on function public.board_get(date,date), public.board_check(int,text), public.board_add(int,text,date,int[],int,int,text,text), public.board_delete(int,text,uuid) to anon, authenticated;
revoke all on function public._board_club(int,text) from public, anon, authenticated;
revoke all on function public.admin_save_club(int,text,boolean), public.admin_reset_club_code(int) from public, anon;
grant execute on function public.admin_save_club(int,text,boolean), public.admin_reset_club_code(int) to authenticated;
grant select on public.clubs to authenticated;
