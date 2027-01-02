-- 14: 요일 배정 수정 / 시간 한꺼번에 옮기기
-- 아직 예약(이용일 6일 전 07:00)이 열리지 않은 날의 배정만 바꿈
create or replace function public._rule_from_date() returns date language sql stable as $$
  select case when (now() at time zone 'Asia/Seoul')::time >= time '07:00'
              then (now() at time zone 'Asia/Seoul')::date + 7
              else (now() at time zone 'Asia/Seoul')::date + 6 end
$$;

create or replace function public._rule_check(p_id uuid, p_weekday int, p_member int, p_court int, p_start int, p_hours int)
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if p_start < 6 or p_start + p_hours > 22 or p_hours not in (1,2) then raise exception '시간이 올바르지 않아요'; end if;
  if exists (select 1 from assignment_rules where id <> p_id and weekday = p_weekday and member_id = p_member) then
    raise exception '이 요일에 이미 배정된 회원이에요 (1인 1일 1회)'; end if;
  if p_court is not null then
    if exists (select 1 from assignment_rules where id <> p_id and weekday = p_weekday and court = p_court
               and start_hour < p_start + p_hours and p_start < start_hour + hours and not (start_hour = p_start and hours = p_hours)) then
      raise exception '%요일 코트% %시~%시가 다른 배정과 겹쳐요', (array['일','월','화','수','목','금','토'])[p_weekday+1], p_court, p_start, p_start+p_hours; end if;
    if (select count(*) from assignment_rules where id <> p_id and weekday = p_weekday and court = p_court and start_hour = p_start and hours = p_hours) >= 2 then
      raise exception '같은 코트·시간에는 최대 2명(예약자+예비)까지 넣을 수 있어요'; end if;
  end if;
end $$;

create or replace function public.admin_update_rule(p_id uuid, p_member_id int, p_court int, p_start int, p_hours int)
returns date language plpgsql security definer set search_path = public as $$
declare r assignment_rules; f date := public._rule_from_date();
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  select * into r from assignment_rules where id = p_id;
  if r.id is null then raise exception '배정을 찾지 못했어요'; end if;
  perform public._rule_check(p_id, r.weekday, p_member_id, p_court, p_start, p_hours);
  update assignment_rules set member_id = p_member_id, court = p_court, start_hour = p_start, hours = p_hours where id = p_id;
  update assignments set member_id = p_member_id, court = p_court, start_hour = p_start, hours = p_hours where rule_id = p_id and date >= f;
  perform public.ensure_assignments(70);
  return f;
end $$;

-- 여러 배정 시간을 한꺼번에 옮기기 (예: 토·일 2번 코트 +1시간)
create or replace function public.admin_shift_rules(p_weekdays int[], p_court int, p_delta int)
returns json language plpgsql security definer set search_path = public as $$
declare f date := public._rule_from_date(); n int; r record;
begin
  if not public.is_admin() then raise exception '예약관리자만 할 수 있어요'; end if;
  if p_delta = 0 or abs(p_delta) > 6 then raise exception '옮길 시간이 올바르지 않아요'; end if;
  if exists (select 1 from assignment_rules where weekday = any(p_weekdays) and (p_court is null or court = p_court)
             and (start_hour + p_delta < 6 or start_hour + hours + p_delta > 22)) then
    raise exception '옮기면 06시~22시를 벗어나는 배정이 있어요'; end if;
  create temp table _mv on commit drop as
    select id from assignment_rules where weekday = any(p_weekdays) and (p_court is null or court = p_court);
  update assignment_rules set start_hour = start_hour + p_delta where id in (select id from _mv);
  get diagnostics n = row_count;
  -- 옮긴 뒤 겹침 확인
  for r in select * from assignment_rules where id in (select id from _mv) loop
    perform public._rule_check(r.id, r.weekday, r.member_id, r.court, r.start_hour, r.hours);
  end loop;
  update assignments a set start_hour = ar.start_hour from assignment_rules ar
    where a.rule_id = ar.id and ar.id in (select id from _mv) and a.date >= f;
  return json_build_object('rules', n, 'from', f);
end $$;

revoke all on function public.admin_update_rule(uuid,int,int,int,int), public.admin_shift_rules(int[],int,int) from public, anon;
grant execute on function public.admin_update_rule(uuid,int,int,int,int), public.admin_shift_rules(int[],int,int) to authenticated;
revoke all on function public._rule_check(uuid,int,int,int,int,int) from public, anon, authenticated;

-- 14b: 겹침 안내에 겹치는 회원·시간 이름 표시, admin_add_rule도 같은 검사 사용 (Supabase에 적용됨: rule_check_names)
-- 14c: admin_update_rule(p_id,p_member_id,p_court,p_start,p_hours,p_with_partners default true) → json {from, moved[]}
--      함께 시도 짝(같은 요일·코트·시간)을 같이 옮김 (Supabase에 적용됨: rule_update_with_partners)
