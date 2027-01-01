-- 공동 현황판: 수정 + 되돌리기
create table public.board_log(
  id bigserial primary key, club_id int not null references public.clubs(id) on delete cascade,
  batch uuid not null, kind text not null, summary text not null,
  del uuid[] not null default '{}', ins jsonb not null default '[]',
  created_at timestamptz not null default now(), undone_at timestamptz);
create index board_log_club on public.board_log(club_id, id desc);
create index board_log_batch on public.board_log(batch);
alter table public.board_log enable row level security;
revoke all on public.board_log from anon, authenticated;
revoke all on sequence public.board_log_id_seq from anon, authenticated;

create function public._board_txt(d date, c int, s int, h int) returns text language sql immutable set search_path = public as
$$ select to_char(d,'FMMM/FMDD')||' '||c||'번 '||lpad(s::text,2,'0')||'~'||lpad((s+h)::text,2,'0')||'시' $$;

create function public._board_add(c public.clubs, p_date date, p_courts int[], p_start int, p_hours int, p_type text, p_note text, p_batch uuid, p_kind text)
returns int language plpgsql security definer set search_path = public as $$
declare ct int; sr int; cnt int := 0; ob record; lb text; nid uuid; dl uuid[]; old jsonb; e int := p_start + p_hours; t date := public._kst_today();
begin
  perform pg_advisory_xact_lock(7301);
  if p_date is null or p_date < t - 1 or p_date > t + 45 then raise exception '어제부터 45일 뒤까지만 입력할 수 있어요'; end if;
  if p_start is null or p_hours is null or p_start < 6 or p_hours < 1 or e > 22 then raise exception '시간은 06시~22시 사이로 골라 주세요'; end if;
  if p_type is null or p_type not in ('club','joint','monthly') then raise exception '구분이 올바르지 않아요'; end if;
  select (data->>'seniorCourt')::int into sr from club_settings where id=1;
  if p_courts is null or array_length(p_courts,1) is null then raise exception '코트를 골라 주세요'; end if;
  foreach ct in array p_courts loop
    dl := '{}'; old := '[]';
    if ct is null or ct < 1 or ct > 6 then raise exception '코트 번호가 올바르지 않아요'; end if;
    if ct = sr then raise exception '%번은 시니어 고정 코트예요', ct; end if;
    if exists(select 1 from reservations r where r.status='booked' and r.date=p_date and r.court=ct and r.start_hour < e and r.start_hour + r.hours > p_start) then
      raise exception '%번 코트 %시~%시에 헤이리 예약이 있어요', ct, p_start, e; end if;
    select b.label into lb from blocks b where b.date=p_date and b.court=ct and b.type<>'rain' and b.start_hour < e and b.start_hour + b.hours > p_start
      and b.club_id is not null limit 1;
    if found then raise exception '%번 코트 %시~%시에 이미 % 예약이 있어요', ct, p_start, e, lb; end if;
    for ob in select * from blocks b where b.date=p_date and b.court=ct and b.type<>'rain' and b.club_id is null
        and b.start_hour < e and b.start_hour + b.hours > p_start loop
      old := old || to_jsonb(ob);
      delete from blocks where id = ob.id;
      if ob.start_hour < p_start then
        insert into blocks(date,court,start_hour,hours,type,label,note) values (ob.date,ob.court,ob.start_hour,p_start-ob.start_hour,ob.type,ob.label,ob.note) returning id into nid; dl := dl || nid; end if;
      if ob.start_hour + ob.hours > e then
        insert into blocks(date,court,start_hour,hours,type,label,note) values (ob.date,ob.court,e,ob.start_hour+ob.hours-e,ob.type,ob.label,ob.note) returning id into nid; dl := dl || nid; end if;
    end loop;
    insert into blocks(date,court,start_hour,hours,type,label,club_id,note) values (p_date,ct,p_start,p_hours,p_type,c.name,c.id,nullif(trim(coalesce(p_note,'')),'')) returning id into nid;
    dl := dl || nid;
    insert into board_log(club_id,batch,kind,summary,del,ins) values (c.id,p_batch,p_kind,_board_txt(p_date,ct,p_start,p_hours),dl,old);
    cnt := cnt + 1;
  end loop;
  return cnt;
end $$;

create function public._board_del(c public.clubs, p_id uuid, p_batch uuid, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare b blocks;
begin
  perform pg_advisory_xact_lock(7301);
  delete from blocks where id = p_id and club_id = c.id returning * into b;
  if b.id is null then raise exception '우리 클럽 예약만 고치거나 지울 수 있어요'; end if;
  insert into board_log(club_id,batch,kind,summary,ins) values (c.id,p_batch,p_kind,_board_txt(b.date,b.court,b.start_hour,b.hours),jsonb_build_array(to_jsonb(b)));
end $$;

drop function public.board_add(int,text,date,int[],int,int,text,text);
create function public.board_add(p_club int, p_code text, p_date date, p_courts int[], p_start int, p_hours int, p_type text default 'club', p_note text default null, p_batch uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare c clubs := public._board_club(p_club,p_code);
begin
  return _board_add(c,p_date,p_courts,p_start,p_hours,p_type,p_note,coalesce(p_batch,gen_random_uuid()),'add');
end $$;

drop function public.board_delete(int,text,uuid);
create function public.board_delete(p_club int, p_code text, p_id uuid, p_batch uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare c clubs := public._board_club(p_club,p_code);
begin
  perform _board_del(c,p_id,coalesce(p_batch,gen_random_uuid()),'del'); return 1;
end $$;

create function public.board_update(p_club int, p_code text, p_id uuid, p_date date, p_court int, p_start int, p_hours int, p_type text, p_note text default null, p_batch uuid default null)
returns int language plpgsql security definer set search_path = public as $$
declare c clubs := public._board_club(p_club,p_code); k uuid := coalesce(p_batch,gen_random_uuid());
begin
  perform _board_del(c,p_id,k,'edit');
  return _board_add(c,p_date,array[p_court],p_start,p_hours,p_type,p_note,k,'edit');
end $$;

create function public.board_history(p_club int, p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare c clubs := public._board_club(p_club,p_code);
begin
  return (select coalesce(json_agg(x order by x.last desc),'[]') from (
    select batch, min(kind) kind, count(*) n, case when min(kind)='edit' then string_agg(summary,' → ' order by id) else string_agg(summary,', ' order by id) end summary,
      max(created_at) at, max(id) as last, bool_or(undone_at is not null) undone
    from board_log where club_id=c.id and created_at > now() - interval '30 days' group by batch order by max(id) desc limit 10) x);
end $$;

create function public.board_undo(p_club int, p_code text, p_batch uuid) returns int
language plpgsql security definer set search_path = public as $$
declare c clubs := public._board_club(p_club,p_code); l record; o blocks; n int := 0; k int;
begin
  perform pg_advisory_xact_lock(7301);
  for l in select * from board_log where batch=p_batch and club_id=c.id and undone_at is null order by id desc loop
    delete from blocks where id = any(l.del) and (club_id is null or club_id=c.id);
    get diagnostics k = row_count;
    if k <> cardinality(l.del) then raise exception '그 뒤에 바뀐 예약이 있어요. 더 나중에 한 작업부터 되돌려 주세요'; end if;
    for o in select * from jsonb_populate_recordset(null::blocks, l.ins) loop
      if exists(select 1 from blocks b where b.date=o.date and b.court=o.court and b.type<>'rain' and b.start_hour < o.start_hour+o.hours and b.start_hour+b.hours > o.start_hour)
        or (o.type<>'joint' and exists(select 1 from reservations r where r.status='booked' and r.date=o.date and r.court=o.court and r.start_hour < o.start_hour+o.hours and r.start_hour+r.hours > o.start_hour)) then
        raise exception '% 자리에 다른 예약이 들어와서 되돌릴 수 없어요', _board_txt(o.date,o.court,o.start_hour,o.hours); end if;
      insert into blocks select (o).*;
    end loop;
    update board_log set undone_at=now() where id=l.id;
    n := n + 1;
  end loop;
  if n = 0 then raise exception '이미 되돌렸거나 기록이 없어요'; end if;
  return n;
end $$;

revoke all on function public._board_txt(date,int,int,int), public._board_add(public.clubs,date,int[],int,int,text,text,uuid,text), public._board_del(public.clubs,uuid,uuid,text) from public, anon, authenticated;
revoke all on function public.board_add(int,text,date,int[],int,int,text,text,uuid), public.board_delete(int,text,uuid,uuid), public.board_update(int,text,uuid,date,int,int,int,text,text,uuid), public.board_history(int,text), public.board_undo(int,text,uuid) from public;
grant execute on function public.board_add(int,text,date,int[],int,int,text,text,uuid), public.board_delete(int,text,uuid,uuid), public.board_update(int,text,uuid,date,int,int,int,text,text,uuid), public.board_history(int,text), public.board_undo(int,text,uuid) to anon, authenticated;
notify pgrst, 'reload schema';
