-- 11: 대신 잡아 준 예약 표시(원래 배정자)
alter table public.reservations add column if not exists helped_for integer references public.members(id) on delete set null;
