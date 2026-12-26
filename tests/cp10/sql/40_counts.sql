-- exact counts over the items of this session (superuser reads; no writes). Needs :cl (label)
reset role;
do $$
declare v_n integer; v_sent integer; v_held integer; v_ledger bigint; v_att integer; v_mock integer; r record;
begin
  select count(*) into v_n from items;
  select count(*) into v_sent from items i join public.pq_deliveries p on p.id = i.d where p.state = 'sent';
  select count(*) into v_held from items i join public.pq_deliveries p on p.id = i.d where p.state = 'held';
  select coalesce(sum(l.used), 0) into v_ledger from contentpilot_private.cp08_quota_ledger l
   where l.scope_kind = 'hub' and l.hub_id in (select hub from items) and l.dubai_day = (clock_timestamp() at time zone 'Asia/Dubai')::date;
  select count(*) into v_att from public.pq_delivery_attempts a where a.delivery_id in (select d from items);
  select count(*) into v_mock from mock_calls;
  raise notice 'COUNTS sent=% held=% refused=% ledger=% attempts=% mock=% n=%', v_sent, v_held, v_n - v_sent - v_held, v_ledger, v_att, v_mock, v_n;
  for r in select coalesce(i.bs, '-') bs, coalesce(i.pc, '-') pc, coalesce(p.state, '-') st, count(*) c from items i left join public.pq_deliveries p on p.id = i.d group by 1, 2, 3 order by 1, 2, 3 loop
    raise notice 'REASON bs=% pc=% state=% n=%', r.bs, r.pc, r.st, r.c;
  end loop;
end $$;
