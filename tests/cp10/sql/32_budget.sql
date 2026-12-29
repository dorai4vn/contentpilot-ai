-- after the wave loop (read-only): items still queued => BUDGET_EXCEEDED if the wall-clock budget (:dl) is spent (UNRUN), else STUCK_QUEUED (FAIL)
reset role;
-- psql variables are not expanded inside $$ bodies: pass the budget verdict through a GUC
select set_config('c10.late', (clock_timestamp() > :'dl'::timestamptz)::text, false);
do $$
begin
  if exists (select 1 from items i join public.pq_deliveries p on p.id = i.d where p.state = 'queued') then
    raise notice '%', case when current_setting('c10.late')::boolean then 'BUDGET_EXCEEDED' else 'STUCK_QUEUED' end;
  end if;
end $$;
