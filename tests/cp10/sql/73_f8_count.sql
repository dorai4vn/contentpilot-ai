-- after the parallel sessions: reconcile (read-only, superuser). Needs :ws
do $$
declare v_n integer; v_sent integer; v_held integer; v_ledger bigint; v_att integer;
begin
  select count(*) into v_n from public.pq_deliveries where workspace_id = :'ws';
  select count(*) into v_sent from public.pq_deliveries where workspace_id = :'ws' and state = 'sent';
  select count(*) into v_held from public.pq_deliveries where workspace_id = :'ws' and state = 'held';
  select coalesce(sum(used), 0) into v_ledger from contentpilot_private.cp08_quota_ledger where workspace_id = :'ws' and scope_kind = 'hub';
  select count(*) into v_att from public.pq_delivery_attempts a join public.pq_deliveries p on p.id = a.delivery_id where p.workspace_id = :'ws';
  raise notice 'F8COUNTS n=% sent=% held=% refused=% ledger=% attempts=%', v_n, v_sent, v_held, v_n - v_sent - v_held, v_ledger, v_att;
end $$;
