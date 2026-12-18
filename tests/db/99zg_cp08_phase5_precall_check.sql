\set ON_ERROR_STOP on
-- CP08 phase 5 checkpoint A (INCOMPLETE): structural/ACL assertions for cp08_precall_check. Behavioural AO-1..AO-8 / C-13 / C-14 come in later checkpoints.
-- Disposable database only; ONE transaction ending in ROLLBACK.
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.proconfig @> array['search_path=""'] and p.proconfig @> array['lock_timeout=3s']
                     and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
                   from pg_proc p where p.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure), 'precall_check: VOLATILE definer, fixed search_path, lock_timeout, authenticated only');
select pg_temp.ok((select p.provolatile = 'v' and p.prosecdef and p.prosrc ~ 'pg_advisory_xact_lock_shared' and p.prosrc ~ 'transaction_isolation'
                     and p.prosrc !~* '\m(insert|update|delete)\s' -- read-only: no write statements in the gate
                     and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
                   from pg_proc p where p.oid = 'contentpilot_private.cp08_precall_gate(uuid)'::regprocedure), 'precall_gate: private, VOLATILE, advisory SHARED, isolation check, no writes');
select pg_temp.ok((select p.prosrc !~* '\m(insert|update|delete)\s' from pg_proc p where p.oid = 'public.cp08_precall_check(uuid,uuid,bigint)'::regprocedure), 'precall_check: no write statements');
-- unauthenticated / unknown delivery: not allowed (42501), never allow
do $$ begin
  begin perform public.cp08_precall_check(gen_random_uuid(), gen_random_uuid(), 1); raise exception 'ASSERTION FAILED: expected 42501';
  exception when sqlstate '42501' then raise notice 'ok - unknown delivery => 42501'; end;
end $$;
rollback;
