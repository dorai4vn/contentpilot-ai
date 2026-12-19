\set ON_ERROR_STOP on
-- CP06 engine role bootstrap (issue #165): re-runs the migration's role block against a pre-existing role. Disposable database only.
-- Needs cwd = repo root (npm run test:db). Everything runs in one transaction and is rolled back.
\set blk `sed -n '/^-- Fresh disposable/,/^end \$\$;/p' supabase/migrations/20261211090000_cp06_variant_engine_core.sql | sed -e '/^--/d'`
create function pg_temp.check_mode(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'ASSERTION FAILED: %', message; end if;
  raise notice 'ok - %', message;
end $$;
create function pg_temp.unsafe_rejected(attr text, blk text) returns void language plpgsql as $$
begin
  execute 'alter role contentpilot_cp06_engine ' || attr;
  begin
    execute blk;
    raise exception 'ASSERTION FAILED: unsafe pre-existing role (%) was accepted', attr;
  exception when insufficient_privilege then
    raise notice 'ok - unsafe pre-existing role rejected: %', attr;
  end;
  execute 'alter role contentpilot_cp06_engine ' || case attr when 'login' then 'nologin' else 'no' || attr end;
end $$;
create function pg_temp.run(blk text) returns void language plpgsql as $$ begin execute blk; end $$;
begin;
select pg_temp.check_mode(length(:'blk') > 100, 'role block extracted from migration');
-- Safe pre-existing role: no-op.
select pg_temp.run(:'blk');
-- Pre-existing but INHERIT: re-pinned to NOINHERIT.
alter role contentpilot_cp06_engine inherit;
select pg_temp.run(:'blk');
select pg_temp.check_mode((select not rolinherit from pg_roles where rolname = 'contentpilot_cp06_engine'), 'inherit re-pinned to NOINHERIT');
select pg_temp.unsafe_rejected('login', :'blk');
select pg_temp.unsafe_rejected('createrole', :'blk');
select pg_temp.unsafe_rejected('createdb', :'blk');
select pg_temp.unsafe_rejected('replication', :'blk');
select pg_temp.unsafe_rejected('bypassrls', :'blk');
select pg_temp.unsafe_rejected('superuser', :'blk');
select pg_temp.check_mode((select not (rolcanlogin or rolsuper or rolcreaterole or rolcreatedb or rolinherit or rolreplication or rolbypassrls)
  from pg_roles where rolname = 'contentpilot_cp06_engine'), 'role restored to safe state');
rollback;
