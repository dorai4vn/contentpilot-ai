-- after the parallel sessions: reconcile (read-only, superuser). Needs :ws
-- psql variables are not expanded inside $$ bodies: pass the workspace through a GUC
-- deferred = still queued with no attempt consumed (N-RL rate bucket moved next_attempt_at); stuck = queued after an attempt, or left leased/sending; refused = every other state
select set_config('c10.f8ws', :'ws', false);
do $$
declare v_ws uuid := current_setting('c10.f8ws')::uuid; v_n integer; v_sent integer; v_held integer; v_def integer; v_stuck integer; v_ledger bigint; v_att integer;
begin
  select count(*), count(*) filter (where state = 'sent'), count(*) filter (where state = 'held'),
         count(*) filter (where state = 'queued' and attempt_count = 0),
         count(*) filter (where (state = 'queued' and attempt_count > 0) or state in ('leased', 'sending'))
    into v_n, v_sent, v_held, v_def, v_stuck from public.pq_deliveries where workspace_id = v_ws;
  select coalesce(sum(used), 0) into v_ledger from contentpilot_private.cp08_quota_ledger where workspace_id = v_ws and scope_kind = 'hub';
  select count(*) into v_att from public.pq_delivery_attempts a join public.pq_deliveries p on p.id = a.delivery_id where p.workspace_id = v_ws;
  raise notice 'F8COUNTS n=% sent=% held=% deferred=% stuck=% refused=% ledger=% attempts=%', v_n, v_sent, v_held, v_def, v_stuck, v_n - v_sent - v_held - v_def - v_stuck, v_ledger, v_att;
end $$;
