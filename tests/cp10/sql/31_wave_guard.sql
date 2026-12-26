-- one wave only while something is still queued and the wall-clock budget (:dl) is not spent. Needs :ws :worker :dl :dir
reset role;
select not exists (select 1 from items i join public.pq_deliveries p on p.id = i.d where p.state = 'queued') or clock_timestamp() > :'dl'::timestamptz as stop \gset
\if :stop
\else
\i :dir/30_wave.sql
select pg_sleep(0.3);
\endif
