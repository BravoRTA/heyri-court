-- 09: 입력 되돌리기 기록 + 월 정산 자동 생성(매월 31일 14:00 KST)

-- 1) 되돌리기 기록
create table if not exists public.action_log(
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  member_id integer references public.members(id) on delete set null,
  kind text not null,
  summary text not null,
  undo jsonb not null default '{}'::jsonb,
  undone_at timestamptz
);
create index if not exists action_log_member_idx on public.action_log(member_id, created_at desc);
alter table public.action_log enable row level security;
drop policy if exists p_log_select on public.action_log;
drop policy if exists p_log_insert on public.action_log;
drop policy if exists p_log_update on public.action_log;
create policy p_log_select on public.action_log for select using (public.is_admin() or member_id = public.my_member_id());
create policy p_log_insert on public.action_log for insert with check (public.is_member() and (public.is_admin() or member_id = public.my_member_id()));
create policy p_log_update on public.action_log for update using (public.is_admin() or member_id = public.my_member_id()) with check (public.is_admin() or member_id = public.my_member_id());

-- 2) 월 정산 스냅샷
create table if not exists public.monthly_settlements(
  month text primary key,
  created_at timestamptz not null default now(),
  total integer not null default 0,
  cnt integer not null default 0,
  data jsonb not null default '[]'::jsonb
);
alter table public.monthly_settlements enable row level security;
drop policy if exists p_ms_select on public.monthly_settlements;
create policy p_ms_select on public.monthly_settlements for select using (public.is_admin());

-- 3) 요금 계산 (앱의 resPrice 와 같은 규칙)
create or replace function public.calc_settlement(p_month text)
returns table(member_id integer, name text, total integer, cnt integer, items jsonb)
language sql stable security definer set search_path = public as $$
  with st as (select data from club_settings where id = 1),
  r as (
    select rs.*, m.name as mname
    from reservations rs join members m on m.id = rs.member_id
    where to_char(rs.date, 'YYYY-MM') = p_month
  ),
  hrs as (
    select r.id, r.member_id, r.mname, r.date, r.court, r.start_hour, r.hours, r.status, r.cancelled_on,
           h as hr,
           (extract(dow from r.date) in (0,6) or (r.date::text) in (select jsonb_array_elements_text(st.data->'holidays') from st)) as off,
           exists(select 1 from blocks b where b.type='joint' and b.date=r.date and b.court=r.court and h>=b.start_hour and h<b.start_hour+b.hours) as joint
    from r, generate_series(r.start_hour, r.start_hour + r.hours - 1) h
  ),
  priced as (
    select hrs.*, (select case when off then
              (case when hr >= (st.data->>'nightStart')::int then (st.data->'rates'->'we'->>'night')::int else (st.data->'rates'->'we'->>'day')::int end)
            else
              (case when hr >= (st.data->>'nightStart')::int then (st.data->'rates'->'wd'->>'night')::int else (st.data->'rates'->'wd'->>'day')::int end)
            end from st) as rate
    from hrs
  ),
  per as (
    select id, member_id, mname, date, court, start_hour, hours, status, cancelled_on,
           sum(case when joint then 0 else rate end)::int as full_price
    from priced group by id, member_id, mname, date, court, start_hour, hours, status, cancelled_on
  ),
  fin as (
    select per.*, case status
      when 'booked' then full_price
      when 'self_cancel' then case when (date - coalesce(cancelled_on, date)) >= 3 then 0 else full_price end
      else 0 end as price
    from per
  )
  select mm.id, mm.name,
         coalesce(sum(f.price),0)::int,
         count(f.id) filter (where f.status='booked')::int,
         coalesce(jsonb_agg(jsonb_build_object('date',f.date,'court',f.court,'start',f.start_hour,'hours',f.hours,'status',f.status,'price',f.price) order by f.date, f.start_hour) filter (where f.id is not null), '[]'::jsonb)
  from members mm left join fin f on f.member_id = mm.id
  group by mm.id, mm.name, mm.sort
  order by mm.sort, mm.id
$$;
revoke all on function public.calc_settlement(text) from public, anon, authenticated;

-- 4) 정산 생성 + 예약관리자 알림 (알림이 들어가면 푸시도 자동 발송)
create or replace function public._make_settlement(p_month text, p_notify boolean)
returns void language plpgsql security definer set search_path = public as $$
declare d jsonb; t int; c int; payers int;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id',member_id,'name',name,'total',total,'cnt',cnt,'items',items)), '[]'::jsonb),
         coalesce(sum(total),0), coalesce(sum(cnt),0), count(*) filter (where total>0)
    into d, t, c, payers from public.calc_settlement(p_month);
  insert into monthly_settlements(month, created_at, total, cnt, data) values (p_month, now(), t, c, d)
  on conflict (month) do update set created_at = now(), total = excluded.total, cnt = excluded.cnt, data = excluded.data;
  if p_notify then
    insert into notes(to_admin, text) values (true,
      format('💰 %s월 정산 내역이 만들어졌어요. 총 %s원 · 예약 %s건 · 지급 대상 %s명. 정산 탭에서 확인하고 단톡방에 안내하세요.',
             ltrim(substr(p_month,6,2),'0'), to_char(t,'FM999,999,999'), c, payers));
  end if;
end $$;
revoke all on function public._make_settlement(text, boolean) from public, anon, authenticated;

-- 예약관리자가 앱에서 직접 (다시) 만들기
create or replace function public.admin_make_settlement(p_month text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  if p_month !~ '^\d{4}-\d{2}$' then raise exception '월 형식이 올바르지 않아요'; end if;
  perform public._make_settlement(p_month, false);
end $$;
revoke all on function public.admin_make_settlement(text) from public, anon;
grant execute on function public.admin_make_settlement(text) to authenticated;

-- 5) 매일 14:00 KST(05:00 UTC)에 깨워서, "그 달의 31일"일 때만 생성.
--    31일이 없는 달(2·4·6·9·11월)은 그 달 마지막 날에 생성.
create or replace function public.settlement_tick()
returns text language plpgsql security definer set search_path = public as $$
declare k date := (now() at time zone 'Asia/Seoul')::date; last_day date; mon text;
begin
  last_day := (date_trunc('month', k) + interval '1 month - 1 day')::date;
  if k <> last_day then return 'skip'; end if;
  mon := to_char(k, 'YYYY-MM');
  if exists(select 1 from monthly_settlements where month = mon and created_at::date = now()::date) then return 'already'; end if;
  perform public._make_settlement(mon, true);
  return 'made ' || mon;
end $$;
revoke all on function public.settlement_tick() from public, anon, authenticated;

do $$ begin
  perform cron.unschedule('settlement-monthly') where exists(select 1 from cron.job where jobname='settlement-monthly');
exception when others then null; end $$;
select cron.schedule('settlement-monthly', '0 5 28-31 * *', $$select public.settlement_tick()$$);
