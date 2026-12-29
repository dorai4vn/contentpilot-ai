\set ON_ERROR_STOP on
-- CP10 Stage D harness helpers (NOT under tests/db: the CI DB suite never runs this). Disposable cp10_ database only; psql autocommit, no wrapping transaction.
-- Measured path = real RPCs as real identities (set role authenticated + request.jwt.claim.sub). No DML on approval/attempt/lease/ledger rows.
-- The mock publisher is a pg_temp counter, bumped only by pg_temp.mock_publish AFTER a committed cp08_precall_check 'allow' (each step is its own autocommit statement).
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.denied(q text, st text, m text) returns void language plpgsql as $$
begin
  begin execute q; raise exception 'ASSERTION FAILED: % did not raise', m;
  exception when others then if sqlerrm like 'ASSERTION FAILED%' then raise; end if; if sqlstate <> st then raise exception 'ASSERTION FAILED: % raised % (%)', m, sqlstate, sqlerrm; end if; end;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
create function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;
create function pg_temp.env(k text, body text) returns text language sql as $$
  select 'v1.' || k || '.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.' || body $$;
create function pg_temp.item(oid text, claim text, txt text, qc_outcome text default 'qc_text_pass') returns jsonb language sql as $$
  select jsonb_build_object('output_id', oid, 'model_id', 'fake-model', 'qc_code_version', 'qc-1',
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', txt, 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(claim))),
    'qc', jsonb_build_object('outcome', qc_outcome, 'results', jsonb_build_array(jsonb_build_object('rule_id', 'facts', 'result', 'pass', 'reason_code', null))))
$$;
create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.phase(t text) returns void language plpgsql as $$ begin raise notice 'PHASE % %', t, extract(epoch from clock_timestamp()); end $$;

-- one row per channel/delivery under test (n is globally unique in a session)
create temp table items (n integer primary key, ws uuid, hub uuid, proj uuid, ch uuid, var uuid, mode text,
  d uuid, tok uuid, fence bigint, enq text, rel text, req jsonb, appr text, bs text, pc text, fin text, mock integer not null default 0);
create temp table mock_calls (seq bigserial primary key, delivery_id uuid not null);
grant all on items, mock_calls to authenticated;
grant usage on sequence mock_calls_seq_seq to authenticated;
-- duplicate send = abort (never more than one mock call per delivery)
create function pg_temp.mock_publish(p_n integer) returns void language plpgsql as $$
declare v_d uuid; v_m integer;
begin
  select d, mock into v_d, v_m from items where n = p_n;
  if v_m <> 0 then raise exception 'ASSERTION FAILED: duplicate send for item %', p_n; end if;
  insert into mock_calls (delivery_id) values (v_d);
  update items set mock = 1 where n = p_n;
  raise notice 'MOCKED %', v_d;
end $$;
create function pg_temp.mock_n(d_ uuid) returns integer language sql as $$ select count(*)::integer from mock_calls where delivery_id = d_ $$;

-- invoker-rights wrappers: ONE real RPC each, result stored in items. Identity/role is whatever the caller session set.
create function pg_temp.w_enq(p_n integer) returns void language plpgsql as $$
declare i items%rowtype; r jsonb;
begin select * into i from items where n = p_n; r := public.pq_enqueue_delivery(i.ws, i.hub, i.var, 1);
  update items set d = (r ->> 'delivery_id')::uuid, enq = r ->> 'result' || ':' || coalesce(r ->> 'state', '') where n = p_n; end $$;
create function pg_temp.w_rel(p_n integer) returns void language plpgsql as $$
declare r jsonb; begin r := public.pq_release((select d from items where n = p_n)); update items set rel = r ->> 'result' || coalesce(':' || (r ->> 'reason'), '') where n = p_n; end $$;
create function pg_temp.w_req(p_n integer) returns void language plpgsql as $$
begin update items set req = public.cp08_request_approval(var, 1) where n = p_n; end $$;
create function pg_temp.w_appr(p_n integer) returns void language plpgsql as $$
declare q jsonb; r jsonb;
begin select req into q from items where n = p_n;
  r := public.cp08_approve((q ->> 'approval_id')::uuid, 1, (q ->> 'channel_id')::uuid, (q ->> 'snapshot_id')::uuid, q ->> 'content_sha256');
  update items set appr = r ->> 'result' || coalesce(':' || (r ->> 'reason'), '') where n = p_n; end $$;
create function pg_temp.w_claim(p_ws uuid, p_limit integer default 10) returns integer language plpgsql as $$
declare e jsonb; c integer := 0;
begin
  for e in select * from jsonb_array_elements(public.pq_claim_deliveries(p_ws, p_limit)) loop
    update items set tok = (e ->> 'lease_token')::uuid, fence = (e ->> 'fence')::bigint, bs = null, pc = null where d = (e ->> 'delivery_id')::uuid; c := c + 1;
  end loop; return c;
end $$;
create function pg_temp.w_begin(p_n integer) returns void language plpgsql as $$
declare i items%rowtype; r jsonb;
begin select * into i from items where n = p_n; r := public.pq_begin_send(i.d, i.tok, i.fence);
  update items set bs = coalesce(r ->> 'result', 'null') || coalesce(':' || (r ->> 'reason'), '') where n = p_n; end $$;
create function pg_temp.w_pre(p_n integer) returns void language plpgsql as $$
declare i items%rowtype;
begin select * into i from items where n = p_n; update items set pc = public.cp08_precall_check(i.d, i.tok, i.fence) where n = p_n; end $$;
create function pg_temp.w_fin(p_n integer) returns void language plpgsql as $$
declare i items%rowtype; r jsonb;
begin select * into i from items where n = p_n;
  r := public.pq_finish_delivery(i.d, i.tok, i.fence, 'sent', 'mock-c10-' || p_n, null);
  update items set fin = r ->> 'result' || ':' || coalesce(r ->> 'state', '') where n = p_n; end $$;
-- claim and report whether ONE delivery was among the claimed (used to prove "not claimable"); tokens of claimed items are recorded as in w_claim
create function pg_temp.w_claim_has(p_ws uuid, p_d uuid) returns boolean language plpgsql as $$
declare e jsonb; f boolean := false;
begin
  for e in select * from jsonb_array_elements(public.pq_claim_deliveries(p_ws, 10)) loop
    update items set tok = (e ->> 'lease_token')::uuid, fence = (e ->> 'fence')::bigint, bs = null, pc = null where d = (e ->> 'delivery_id')::uuid;
    if (e ->> 'delivery_id')::uuid = p_d then f := true; end if;
  end loop; return f;
end $$;
-- claim until the target item holds a lease (bounded by p_tries; a rate-bucket shortage only delays next_attempt_at)
create function pg_temp.w_claim_until(p_ws uuid, p_n integer, p_tries integer default 8) returns void language plpgsql as $$
declare k integer := 0;
begin
  while k < p_tries and exists (select 1 from items where n = p_n and tok is null) loop
    perform pg_temp.w_claim(p_ws); k := k + 1;
    if exists (select 1 from items where n = p_n and tok is null) then perform pg_sleep(1); end if;
  end loop;
end $$;
create function pg_temp.info(t text) returns void language plpgsql as $$ begin raise notice 'INFO %', t; end $$;
