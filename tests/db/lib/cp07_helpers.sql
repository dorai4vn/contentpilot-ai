-- CP07 fixture helpers (psql include; pg_temp functions live per session). Used by 99x and lib/cp07_one_channel.sql.
create function pg_temp.check_mode(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.denied(stmt text, expected text, message text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', message;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', message, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
create function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;
create function pg_temp.env(k text, body text) returns text language sql as $$
  select 'v1.' || k || '.' || repeat('S', 22) || '.' || repeat('I', 16) || '.' || repeat('T', 22) || '.' || body $$;
-- one engine-validated item: a body segment linked to `claim`, with a qc verdict
create function pg_temp.item(oid text, claim text, txt text default 'Gamma thắng Delta 1-0 ở vòng này.', qc_outcome text default 'qc_text_pass') returns jsonb language sql as $$
  select jsonb_build_object('output_id', oid, 'model_id', 'fake-model', 'qc_code_version', 'qc-1',
    'segments', jsonb_build_array(jsonb_build_object('field', 'body', 'text', txt, 'break_after', false, 'intent', 'assert', 'claim_ids', jsonb_build_array(claim))),
    'qc', jsonb_build_object('outcome', qc_outcome, 'results', jsonb_build_array(jsonb_build_object('rule_id', 'facts', 'result', case when qc_outcome = 'qc_fail' then 'fail' else 'pass' end, 'reason_code', null))))
$$;
create function pg_temp.png(w integer, h integer, seed text) returns bytea language sql as $$
  select '\x89504e470d0a1a0a0000000d49484452'::bytea || int4send(w) || int4send(h) || '\x0802000000000000'::bytea || convert_to(seed, 'UTF8') $$;
create function pg_temp.jpg(w integer, h integer, seed text) returns bytea language sql as $$
  select '\xffd8ffc0001108'::bytea || substring(int4send(h) from 3) || substring(int4send(w) from 3) || '\x03010000020000030000000000000000000000000000'::bytea || convert_to(seed, 'UTF8') $$;

