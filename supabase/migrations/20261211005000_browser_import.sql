-- Browser import of unified-format sessions with the user's own JWT.
-- Writes were already owner-only via the "for all" owner policies (with check owner_id = auth.uid(),
-- laps/samples/zones/corners via their session's owner). This adds abuse limits and finalize_import().
-- Limits apply to client requests (auth.uid() not null); service-role/loader loads are unrestricted.

-- Bounds that any writer must respect (cheap, no triggers).
alter table public.laps    add constraint laps_lap_number_range check (lap_number between 1 and 60);
alter table public.samples add constraint samples_i_range      check (i between 0 and 12000);

create function public.enforce_client_session_limits() returns trigger
language plpgsql set search_path = '' as $$
begin
  if (select auth.uid()) is null then return new; end if;          -- service role / loader
  if new.is_shared and (tg_op = 'INSERT' or not old.is_shared) then
    raise exception 'sessions cannot be shared by clients' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' and
     (select count(*) from public.sessions s where s.owner_id = (select auth.uid())) >= 5 then
    raise exception 'session limit reached (5 per user): delete one first' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger sessions_client_limits before insert or update on public.sessions
  for each row execute function public.enforce_client_session_limits();

-- finalize_import: run by the owner after inserting session+laps+samples from the browser.
create function public.finalize_import(p_session_id uuid) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare s public.sessions; nl int; ns bigint; res jsonb;
begin
  select * into s from public.sessions where id = p_session_id and owner_id = (select auth.uid());
  if not found then raise exception 'finalize_import: session not found (or not yours)' using errcode = 'P0001'; end if;
  select count(*) into nl from public.laps where session_id = s.id;
  select count(*) into ns from public.samples m join public.laps l on l.id = m.lap_id where l.session_id = s.id;
  if nl = 0 or ns = 0 or nl > 60 or ns > 60000 then
    delete from public.sessions where id = s.id;                    -- reject and clean up
    return jsonb_build_object('ok', false, 'error',
      format('import rejected: %s laps, %s samples (need 1..60 laps and 1..60000 samples)', nl, ns));
  end if;
  update public.sessions set lap_count = nl where id = s.id;
  res := public.compute_session_analysis(s.id);
  return jsonb_build_object('ok', true, 'session_id', s.id, 'laps', nl, 'samples', ns, 'analysis', res);
end $$;
revoke all on function public.finalize_import(uuid) from public, anon;
grant execute on function public.finalize_import(uuid) to authenticated;
