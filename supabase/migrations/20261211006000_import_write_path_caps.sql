-- Abuse hardening for browser imports: enforce caps at the write path, not only in finalize_import.
-- Client requests (auth.uid() not null) are limited; service-role / loader (auth.uid() null) bypass the triggers.
-- Per-session lap cap: laps.lap_number is limited to 1..60 and unique per session, so >60 laps is impossible.
-- Sessions per user: sessions_client_limits trigger (005000) caps at 5.

alter table public.samples drop constraint samples_i_range;
alter table public.samples add constraint samples_i_range check (i between 0 and 4000);

create function public.enforce_session_sample_cap() returns trigger
language plpgsql set search_path = '' as $$
declare over record;
begin
  if (select auth.uid()) is null then return null; end if;
  select l.session_id, count(*) as n into over
  from public.laps l join public.samples m on m.lap_id = l.id
  where l.session_id in (select l2.session_id from public.laps l2 where l2.id in (select lap_id from new_rows))
  group by l.session_id having count(*) > 60000 limit 1;
  if found then
    raise exception 'session sample limit exceeded (max 60000 samples per session)' using errcode = 'P0001';
  end if;
  return null;
end $$;
create trigger samples_session_cap after insert on public.samples
  referencing new table as new_rows for each statement execute function public.enforce_session_sample_cap();
