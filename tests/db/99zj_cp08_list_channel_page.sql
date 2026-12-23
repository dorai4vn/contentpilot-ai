\set ON_ERROR_STOP on
-- CP08 Phase 7.1-C: public.cp08_list_channel_page (additive, SELECT-only, SECURITY INVOKER). Fixture ns c7a on committed CP07 data (after 99zi).
-- Disposable database only; ONE transaction ending in ROLLBACK; inert fixtures only (no send, no network, no provider).
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.denied(stmt text, expected text, m text) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', m;
exception when others then
  if sqlstate <> expected then raise exception 'ASSERTION FAILED: % (got % %)', m, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
-- page rows as the CURRENT role/user: (page, q, platform, status, health, mode, group, parent_stop)
create function pg_temp.pg(p integer, q text default null, plat text default null, st text default null, h text default null, m text default null, g uuid default null, ps text default null)
returns setof public.social_channels language sql as $$
  select c.* from public.cp08_list_channel_page(current_setting('cp08t.ws')::uuid, current_setting('cp08t.hub')::uuid, p, q, plat, st, h, m, g, ps) r
    join public.social_channels c on c.id = r.id order by r.name, r.id $$;
create function pg_temp.n(p integer, q text default null, plat text default null, st text default null, h text default null, m text default null, g uuid default null, ps text default null)
returns bigint language sql as $$ select count(*) from public.cp08_list_channel_page(current_setting('cp08t.ws')::uuid, current_setting('cp08t.hub')::uuid, p, q, plat, st, h, m, g, ps) $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select set_config('cp08t.ws', :'ws', false), set_config('cp08t.hub', :'hub', false);

-- fixture (disposable): 122 channels "Zq 000".."Zq 120" (two share the name "Zq 000" = tie broken by id) on the committed HUB, three groups with mixed stop facts, configured modes
insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref)
  select :'ws'::uuid, :'hub'::uuid, 'telegram', 'Zq ' || lpad(greatest(i - 1, 0)::text, 3, '0'), '-100' || lpad((7710000 + i)::text, 10, '0') from generate_series(1, 122) i;
create temp table zq as select id, name, row_number() over (order by name, id) as rn from public.social_channels where hub_id = :'hub' and name like 'Zq %';
grant select on zq to authenticated, anon;
select pg_temp.ok((select count(*) = 122 from zq), 'fixture: 122 channels');
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ws', :'hub', 'C08 7.1C g1') returning id as g1 \gset
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ws', :'hub', 'C08 7.1C g2') returning id as g2 \gset
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ws', :'hub', 'C08 7.1C g3') returning id as g3 \gset
-- rn 100..104 g1 | 105..109 g1+g2 | 110 g1+g2+g3 | 111..115 g2+g3 | 116..122 g3 ; (rn is 1-based over the 122 fixture channels)
insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id)
  select :'ws'::uuid, :'hub'::uuid, :'g1'::uuid, id from zq where rn between 100 and 110 union all
  select :'ws'::uuid, :'hub'::uuid, :'g2'::uuid, id from zq where rn between 105 and 115 union all
  select :'ws'::uuid, :'hub'::uuid, :'g3'::uuid, id from zq where rn between 110 and 122;
-- group creation auto-creates an inactive stop row: g1 stays inactive, g2 becomes active, g3's row is removed (missing fact)
alter table public.cp08_stops disable trigger cp08_stops_no_delete; -- disposable transaction (rolled back): lets the fixture remove rows to model a MISSING stop fact
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'group' and scope_id = :'g2';
delete from public.cp08_stops where scope_kind = 'group' and scope_id = :'g3';
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, daily_quota)
  select :'ws'::uuid, :'hub'::uuid, id, true, 'semi', 1 from zq where rn <= 60 union all select :'ws'::uuid, :'hub'::uuid, id, false, 'off', 0 from zq where rn between 61 and 70;

-- A. catalog / ACL -------------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select not p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""'] and has_function_privilege('authenticated', p.oid, 'execute')
      and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
      and not exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0)
    from pg_proc p where p.proname = 'cp08_list_channel_page'), 'A1 SECURITY INVOKER STABLE, search_path pinned, authenticated only (no anon/PUBLIC/service_role)');
select pg_temp.ok((select p.prosrc !~* '(insert |update |delete |quota_reserve|cp08_authorize|set_config|service_role|for update|ciphertext|credential_version)' from pg_proc p where p.proname = 'cp08_list_channel_page'),
  'A2 body: no write / reserve / authorize / lock / credential reference');

-- B. negative permission / shape ----------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'stranger'); set role authenticated;
select pg_temp.denied(format($q$select pg_temp.n(1)$q$), '42501', 'B1 outsider denied');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format($q$select count(*) from public.cp08_list_channel_page(%L, gen_random_uuid(), 1)$q$, :'ws'), '42501', 'B2 unknown HUB = 42501');
select pg_temp.denied(format($q$select count(*) from public.cp08_list_channel_page(gen_random_uuid(), %L, 1)$q$, :'hub'), '42501', 'B3 wrong workspace = 42501');
select pg_temp.denied(format($q$select pg_temp.n(1, null, null, null, null, null, gen_random_uuid())$q$), '42501', 'B4 nonexistent group = 42501 (never broadens)');
select pg_temp.denied(format($q$select count(*) from public.cp08_list_channel_page(NULL, %L, 1)$q$, :'hub'), '42501', 'B5 NULL workspace');
select pg_temp.denied($q$select pg_temp.n(0)$q$, '22023', 'B6 page 0');
select pg_temp.denied($q$select pg_temp.n(501)$q$, '22023', 'B7 page 501');
select pg_temp.denied(format($q$select count(*) from public.cp08_list_channel_page(%L, %L, NULL)$q$, :'ws', :'hub'), '22023', 'B8 NULL page');
select pg_temp.denied($q$select pg_temp.n(1, null, 'sms')$q$, '22023', 'B9 bad platform');
select pg_temp.denied($q$select pg_temp.n(1, null, null, 'x')$q$, '22023', 'B10 bad status');
select pg_temp.denied($q$select pg_temp.n(1, null, null, null, 'x')$q$, '22023', 'B11 bad health');
select pg_temp.denied($q$select pg_temp.n(1, null, null, null, null, 'x')$q$, '22023', 'B12 bad mode');
select pg_temp.denied($q$select pg_temp.n(1, null, null, null, null, null, null, 'x')$q$, '22023', 'B13 bad parent filter (never ignored)');
select pg_temp.denied($q$select pg_temp.n(1, repeat('a', 61))$q$, '22023', 'B14 q > 60 chars');
reset role; set role anon;
select pg_temp.denied($q$select pg_temp.n(1)$q$, '42501', 'B15 anon cannot execute');
reset role;
-- a group of ANOTHER HUB (any other hub of the fixture) is refused for this HUB
select h.workspace_id as ows, h.id as ohub from public.hubs h where h.id <> :'hub' order by h.id limit 1 \gset
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ows', :'ohub', 'C08 7.1C foreign') returning id as gf \gset
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.denied(format($q$select pg_temp.n(1, null, null, null, null, null, %L)$q$, :'gf'), '42501', 'B16 group of another HUB/workspace = 42501');

-- C. paging: filters first, then stable (name,id) order, 50 + 1 lookahead ---------------------------------------------------------------------
select pg_temp.ok(pg_temp.n(1, 'Zq') = 51 and pg_temp.n(2, 'Zq') = 51 and pg_temp.n(3, 'Zq') = 22 and pg_temp.n(4, 'Zq') = 0, 'C1 122 matches: pages 1-2 return 51 (50 + lookahead), page 3 = 22, page 4 empty');
select pg_temp.ok((select array_agg(id order by name, id) from (select id, name from pg_temp.pg(1, 'Zq') order by name, id limit 50) a)
    = (select array_agg(id order by rn) from zq where rn <= 50), 'C2 page 1 = first 50 by (name,id); duplicate-name tie broken by id');
select pg_temp.ok((select array_agg(id order by name, id) from (select id, name from pg_temp.pg(2, 'Zq') order by name, id limit 50) a)
    = (select array_agg(id order by rn) from zq where rn between 51 and 100), 'C3 page 2 continues exactly, no overlap or gap');
select pg_temp.ok(pg_temp.n(1, 'zq 1') > 0 and pg_temp.n(1, '%') = 0 and pg_temp.n(1, 'Z_') = 0 and pg_temp.n(1, '\') = 0, 'C4 q is case-insensitive literal substring: %, _ and \ never act as wildcards');
select pg_temp.ok(pg_temp.n(1, 'Zq', 'telegram') = 51 and pg_temp.n(1, 'Zq', 'discord') = 0 and pg_temp.n(1, 'Zq', null, 'archived') = 0 and pg_temp.n(1, 'Zq', null, 'active') = 51
    and pg_temp.n(1, 'Zq', null, null, 'unknown') = 51 and pg_temp.n(1, 'Zq', null, null, 'failing') = 0, 'C5 platform / status / health filters');

-- D. configured mode: only stored rows match (a missing row never matches 'off'), matches beyond the unfiltered first page -----------------------
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, 'semi') = 51 and pg_temp.n(2, 'Zq', null, null, null, 'semi') = 10 and pg_temp.n(1, 'Zq', null, null, null, 'off') = 10
    and pg_temp.n(1, 'Zq', null, null, null, 'auto') = 0, 'D1 mode semi=60 (2 pages), off=10 (stored rows only; 52 channels without a row never match)');

-- E. group + parent stop ---------------------------------------------------------------------------------------------------------------------
select pg_temp.ok(pg_temp.n(1, null, null, null, null, null, :'g1') = 11 and pg_temp.n(1, null, null, null, null, null, :'g2') = 11 and pg_temp.n(1, null, null, null, null, null, :'g3') = 13
    and (select count(distinct id) = count(*) from pg_temp.pg(1, null, null, null, null, null, :'g1')), 'E1 group filter: members beyond the unfiltered first page, no duplicates for multi-membership');
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, null, 'blocked') = 11, 'E2 blocked = any member group active (incl. active + missing at rn 110) = rn 105..115');
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, null, 'unknown') = 7, 'E3 unknown = only groups without a stop row (rn 116..122), never counted as not blocked');
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, null, 'not_blocked') = 51 and pg_temp.n(2, 'Zq', null, null, null, null, null, 'not_blocked') = 51
    and pg_temp.n(3, 'Zq', null, null, null, null, null, 'not_blocked') = 4, 'E4 not_blocked = HUB known inactive and every member group known inactive (no membership counts)');
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, :'g1', 'blocked') = 6 and pg_temp.n(1, 'Zq', 'telegram', 'active', 'unknown', null, :'g2', 'blocked') = 11
    and pg_temp.n(1, 'Zq', null, null, null, 'semi', :'g1', 'not_blocked') = 0, 'E5 combined filters (g1 + blocked = rn 105..110)');
reset role;
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'channel' and scope_id = (select id from zq where rn = 1);
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, null, 'blocked') = 11 and pg_temp.n(1, 'Zq', null, null, null, null, null, 'unknown') = 7, 'E6 a channel-only stop is NOT part of the parent filter');
reset role;
update public.cp08_stops set active = true, version = version + 1 where scope_kind = 'hub' and scope_id = :'hub';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, null, 'blocked') = 51 and pg_temp.n(3, 'Zq', null, null, null, null, null, 'blocked') = 22 and pg_temp.n(1, 'Zq', null, null, null, null, null, 'not_blocked') = 0
    and pg_temp.n(1, 'Zq', null, null, null, null, null, 'unknown') = 0, 'E7 active HUB stop => every channel blocked');
reset role;
update public.cp08_stops set active = false, version = version + 1 where scope_kind = 'hub' and scope_id = :'hub';
savepoint nohub;
delete from public.cp08_stops where scope_kind = 'hub' and scope_id = :'hub';
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, null, 'blocked') = 11 and pg_temp.n(1, 'Zq', null, null, null, null, null, 'unknown') = 51 and pg_temp.n(3, 'Zq', null, null, null, null, null, 'unknown') = 11 and pg_temp.n(1, 'Zq', null, null, null, null, null, 'not_blocked') = 0,
  'E8 missing HUB stop row: known active group still blocks, everything else unknown, never not_blocked');
reset role;
rollback to savepoint nohub;

-- F. viewer = same read, RLS keeps other scopes out ----------------------------------------------------------------------------------------
select pg_temp.as_user(:'viewer'); set role authenticated;
select pg_temp.ok(pg_temp.n(1, 'Zq', null, null, null, null, :'g2', 'blocked') = 11 and pg_temp.n(3, 'Zq') = 22, 'F1 viewer reads the same authorized page');
reset role;
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'group' and scope_id in (:'g1', :'g2', :'g3')) = 2, 'F2 reading wrote nothing (still exactly the 2 fixture group stops)');
-- G. beyond the PostgREST max_rows (1000) window: 1000 more inert channels "Zr 0000".."Zr 0999" (hub now holds >= 1122 channels); matches live ONLY past any unfiltered first page / 1000-row window ----
insert into public.social_channels (workspace_id, hub_id, platform, name, target_ref)
  select :'ws'::uuid, :'hub'::uuid, 'telegram', 'Zr ' || lpad(i::text, 4, '0'), '-100' || lpad((8810000 + i)::text, 10, '0') from generate_series(0, 999) i;
create temp table zr as select id, name, row_number() over (order by name, id) as rn from public.social_channels where hub_id = :'hub' and name like 'Zr %';
grant select on zr to authenticated, anon;
select pg_temp.ok((select count(*) = 1000 from zr) and (select count(*) >= 1122 from public.social_channels where hub_id = :'hub'), 'G0 fixture: 1000 extra channels, hub holds >= 1122 (> PostgREST max_rows)');
insert into public.channel_groups (workspace_id, hub_id, name) values (:'ws', :'hub', 'C08 7.1C g4') returning id as g4 \gset
insert into public.channel_group_members (workspace_id, hub_id, group_id, channel_id) select :'ws'::uuid, :'hub'::uuid, :'g4'::uuid, id from zr where rn > 990;
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates, configured_mode, daily_quota)
  select :'ws'::uuid, :'hub'::uuid, id, true, 'semi', 1 from zr where rn > 900;
select pg_temp.as_user(:'mgr'); set role authenticated;
select pg_temp.ok(pg_temp.n(1, 'Zr') = 51 and pg_temp.n(20, 'Zr') = 50 and pg_temp.n(21, 'Zr') = 0 and pg_temp.n(19, 'Zr') = 51, 'G1 1000 matches: full pages return 50 + lookahead, last page (20) exactly 50, page 21 empty');
select pg_temp.ok((select array_agg(id order by name, id) from (select id, name from pg_temp.pg(20, 'Zr') order by name, id limit 50) a) = (select array_agg(id order by rn) from zr where rn > 950),
  'G2 page 20 = the last 50 by (name,id): stable order past row 1000');
select pg_temp.ok(pg_temp.n(1, 'Zr', null, null, null, 'semi') = 51 and pg_temp.n(2, 'Zr', null, null, null, 'semi') = 50 and pg_temp.n(3, 'Zr', null, null, null, 'semi') = 0,
  'G3 mode semi = 100 members, all beyond the first 900 rows: page 1 = 51 (50+1), page 2 = 50, no truncation');
select pg_temp.ok(pg_temp.n(1, null, null, null, null, null, :'g4') = 10 and pg_temp.n(2, null, null, null, null, null, :'g4') = 0
    and (select array_agg(id order by name, id) from pg_temp.pg(1, null, null, null, null, null, :'g4')) = (select array_agg(id order by rn) from zr where rn > 990), 'G4 group of the 10 LAST channels returns exactly those 10');
select pg_temp.ok(pg_temp.n(1, 'Zr', null, null, null, 'semi', :'g4', 'not_blocked') = 10 and pg_temp.n(1, 'Zr', 'telegram', 'active', 'unknown', 'semi', :'g4', 'blocked') = 0 and pg_temp.n(1, 'Zr', null, null, null, 'off', :'g4') = 0,
  'G5 combined q + mode + group + parent filters count exactly (10 / 0 / 0)');
select pg_temp.ok(pg_temp.n(1, 'Zr', null, null, null, null, null, 'not_blocked') = 51 and pg_temp.n(20, 'Zr', null, null, null, null, null, 'not_blocked') = 50 and pg_temp.n(1, 'Zr', null, null, null, null, null, 'unknown') = 0,
  'G6 parent filter not_blocked spans all 1000 (HUB + every group known inactive); unknown = 0');
reset role;
rollback;
