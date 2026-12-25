-- budget overrun marker: items still queued after the wave loop (read-only)
reset role;
do $$
begin
  if exists (select 1 from items i join public.pq_deliveries p on p.id = i.d where p.state = 'queued') then
    raise notice 'BUDGET_EXCEEDED';
  end if;
end $$;
