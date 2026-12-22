\set ON_ERROR_STOP on
-- CP08 phase 1 schema regression (disposable database only; single transaction ending in ROLLBACK). Catalog + guard behaviour on committed fixtures.
-- Sections 1-5 catalog; section 6 row-level on committed CP06/CP07 fixtures. Rollback smoke: tests/db/rollback/cp08_phase1_rollback.sh.
begin;
create function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin
  if c is distinct from true then raise exception 'ASSERTION FAILED: %', m; end if;
  raise notice 'ok - %', m;
end $$;
create function pg_temp.as_user(u text) returns void language sql as $$ select set_config('request.jwt.claim.sub', u, false) $$;
create function pg_temp.denied(stmt text, expected text, m text, msgpat text default null) returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'ASSERTION FAILED: % (statement succeeded)', m;
exception when others then
  if sqlstate <> expected or (msgpat is not null and sqlerrm not like '%' || msgpat || '%') then raise exception 'ASSERTION FAILED: % (got % %)', m, sqlstate, sqlerrm; end if;
  raise notice 'ok - %', m;
end $$;

-- 1. legacy shared guard untouched; CP08 send stays DENY
select pg_temp.ok((select p.prosrc !~* 'cp08' from pg_proc p where p.oid = 'contentpilot_private.guard_mode_route()'::regprocedure), 'guard_mode_route() has no CP08 condition (CP04.1 positive path preserved)');
select pg_temp.ok(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed' and not exists (select 1 from contentpilot_private.cp08_hub_settings where send_enabled), 'pq_send_authorization still hard-denies an unknown delivery and no hub has send_enabled (default closed)');
select pg_temp.ok((select p.prosrc !~* 'cp08_hub_settings|cp08_stops' from pg_proc p where p.proname in ('claim_social_deliveries', 'finish_social_delivery') and p.pronamespace = 'public'::regnamespace limit 1), 'FN12 claim/finish do not read CP08 tables');

-- 2. closed audit detail: typed keys + closed values only; canary secrets / free text / URLs / ids rejected
select pg_temp.ok(contentpilot_private.cp08_detail_ok('{"code":"stop_set","scope":"hub","count":3,"ok":true}'), 'detail: closed keys/values accepted');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"note":"hello"}'), 'detail: unknown key rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"sk-live-abc123"}'), 'detail: token-like canary rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"abcdef0123456789abcdef0123456789"}'), 'detail: hex/id-like canary rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"https://example.test/x"}'), 'detail: URL rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"hub","count":-1}'), 'detail: negative number rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":"hub","count":1.5}'), 'detail: non-integer rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":{"a":"hub"}}'), 'detail: nested object rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('{"code":null}'), 'detail: null rejected');
select pg_temp.ok(not contentpilot_private.cp08_detail_ok('[]'), 'detail: non-object rejected');

-- 3. schema shape: attempt FK deferred (reserve before pq_begin_send inserts the attempt); self_approved has no NULL loophole
select pg_temp.ok((select c.condeferrable and c.condeferred from pg_constraint c where c.conname = 'cp08_quota_events_attempt_fkey'), 'quota events -> attempts FK is DEFERRABLE INITIALLY DEFERRED');
select pg_temp.ok((select pg_get_constraintdef(c.oid) ~ 'COALESCE' from pg_constraint c where c.conname = 'cp08_approvals_self'), 'approvals self_approved check uses COALESCE (no NULL loophole)');

-- 4. ACL: private tables have no API grant; public tables are select-only for authenticated, none for anon
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants g where g.table_schema = 'contentpilot_private' and g.table_name like 'cp08\_%'
    and g.grantee in ('anon', 'authenticated', 'service_role', 'PUBLIC')), 'private CP08 tables have no API grant');
select pg_temp.ok(not exists (select 1 from information_schema.role_table_grants g where g.table_schema = 'public' and g.table_name like 'cp08\_%'
    and (g.grantee in ('anon', 'service_role', 'PUBLIC') or (g.grantee = 'authenticated' and g.privilege_type <> 'SELECT'))), 'public CP08 tables: authenticated SELECT only');
select pg_temp.ok((select bool_and(c.relrowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('public', 'contentpilot_private') and c.relname like 'cp08\_%' and c.relkind = 'r'), 'RLS enabled on every CP08 table');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace in ('public'::regnamespace, 'contentpilot_private'::regnamespace) and p.proname like 'cp08\_%' and p.proname not in ('cp08_request_approval', 'cp08_approve', 'cp08_approve_bulk', 'cp08_reject_approval', 'cp08_revoke_approval', 'cp08_submit_human_edit', 'cp08_record_edit_qc',
      'cp08_set_stop', 'cp08_clear_stop', 'cp08_effective_stop', 'cp08_set_channel_automation', 'cp08_set_channel_automation_bulk', 'cp08_precall_check', 'cp08_read_effective_state', 'cp08_list_channel_page')
    and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))), 'no CP08 function is executable by API roles');

-- 5. stops: every existing object has exactly one inactive stop row; send switch absent = deny
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'hub') = (select count(*) from public.hubs), 'one hub stop per hub');
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'group') = (select count(*) from public.channel_groups), 'one group stop per group');
select pg_temp.ok((select count(*) from public.cp08_stops where scope_kind = 'channel') = (select count(*) from public.social_channels), 'one channel stop per channel');
select pg_temp.ok(not exists (select 1 from public.cp08_stops where active or version <> 1), 'all backfilled stops inactive at version 1');
select pg_temp.ok(not exists (select 1 from contentpilot_private.cp08_hub_settings where send_enabled), 'no HUB has send_enabled');
-- UX-05: the CP08 config tables hold ONLY automation state keyed to the existing channel; identity/name/platform/status/credential live solely in social_channels (no duplicate column or table)
select pg_temp.ok(not exists (select 1 from information_schema.columns where table_name in ('cp08_channel_automation', 'cp08_hub_settings', 'cp08_stops') and table_schema in ('public', 'contentpilot_private')
  and column_name ~ '^(name|title|platform|kind|status|target_ref|credential.*|.*token.*|.*secret.*|.*ciphertext.*)$'), 'UX-05: CP08 config tables carry no duplicated channel name/platform/status/credential column');
select pg_temp.ok(not exists (select 1 from pg_tables where schemaname in ('public', 'contentpilot_private') and tablename ~ '^cp08_.*(channels?|credentials?|platforms?)$' and tablename <> 'cp08_channel_automation'), 'UX-05: no second CP08 channel/credential/platform table');
select pg_temp.ok(exists (select 1 from pg_constraint where conname = 'cp08_channel_automation_channel_fkey' and contype = 'f' and confrelid = 'public.social_channels'::regclass and conrelid = 'public.cp08_channel_automation'::regclass), 'UX-05: channel automation references the existing social_channels row (real FK)');
select pg_temp.denied($$delete from public.cp08_stops where scope_kind = 'hub'$$, '42501', 'stop rows cannot be deleted');
select pg_temp.denied($$update public.cp08_stops set version = version + 2 where scope_kind = 'hub'$$, '23514', 'stop version must advance by exactly one');
select pg_temp.denied($$update public.cp08_stops set scope_kind = 'group' where scope_kind = 'hub'$$, '23514', 'stop scope immutable');
select pg_temp.denied($$insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action, detail) select workspace_id, id, 'stop_set', '{"code":"sk-live-1"}' from public.hubs limit 1$$, '23514', 'audit rejects canary detail');


-- 6. row-level fixtures: committed CP06/CP07 data (ns c7a). Project is DERIVED from hubs.project_id; the dynamic route points at the HUB's SECOND channel,
-- deliveries are on the FIRST channel (a non-route channel of the same HUB/project).
\set ws 'c7a00000-0000-0000-0000-000000000001'
\set xws 'c8a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set gw '00000000-0000-0000-0000-0000000c7a12'
\set nw '00000000-0000-0000-0000-0000000c7a13'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select project_id as proj from public.hubs where id = :'hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as chx from public.social_channels where hub_id = :'hub' \gset
-- 99x seeded extra stories: ONE deterministic variant per channel (lowest id) so every \gset yields exactly one row
select id as var1 from public.cv_variants where channel_id = :'ch1' order by id limit 1 \gset
select id as varx from public.cv_variants where channel_id = :'chx' order by id limit 1 \gset
select story_id as story, snapshot_id as snap1, content_sha256 as sha1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select snapshot_id as snapx from public.cv_variant_revisions where variant_id = :'varx' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select asset_id as assetx from public.cv_variant_asset_bindings where variant_id = :'varx' and revision = 1 \gset
select story_id as storyx from public.cv_variants where id = :'varx' \gset
-- real auth context (production triggers stay active): owner creates a project in ws; an outsider creates its own foreign workspace + project
select pg_temp.as_user(:'owner');
insert into public.content_projects (workspace_id, name) values (:'ws', 'C08 other project') returning id as proj_other \gset
select pg_temp.as_user(:'stranger');
insert into public.workspaces (id, name) values (:'xws', 'C08 foreign WS');
insert into public.content_projects (workspace_id, name) values (:'xws', 'C08 foreign project') returning id as proj_xws \gset
select pg_temp.as_user(:'owner');
select (clock_timestamp() at time zone 'Asia/Dubai')::date as day \gset
select pg_temp.ok(:'chx' <> :'ch1' and :'proj_xws' <> :'proj' and :'proj_other' <> :'proj' and :'snapx' <> :'snap1', 'fixtures: second channel of the SAME hub + other/foreign projects resolved');
select set_config('c08q.ws', :'ws', false), set_config('c08q.hub', :'hub', false);
-- deterministic idempotency key exactly as CP07 requires: sha256(workspace|hub|story|channel|epoch)
create function pg_temp.nd(e integer, ch uuid, var uuid, st uuid, snap uuid, asset uuid) returns uuid security definer language plpgsql as $$
declare v_id uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (current_setting('c08q.ws')::uuid, current_setting('c08q.hub')::uuid, st, ch, 'telegram', var, e, 1, snap, asset, 'telegram_photo', 1,
    encode(sha256(convert_to(current_setting('c08q.ws') || '|' || current_setting('c08q.hub') || '|' || st::text || '|' || ch::text || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  return v_id;
end $$;
create function pg_temp.attempt(d uuid, n integer) returns void security definer language sql as $$
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision)
  select workspace_id, hub_id, id, n, variant_id, revision from public.pq_deliveries where id = d $$;
create function pg_temp.ev(d uuid, n integer, proj uuid, scope text, kind text, day date) returns void security definer language plpgsql as $$
begin
  insert into contentpilot_private.cp08_quota_events (workspace_id, hub_id, project_id, delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind)
  values (current_setting('c08q.ws')::uuid, current_setting('c08q.hub')::uuid, proj, d, n, scope,
          case scope when 'fn12_project_day' then (select hu.project_id::text from public.hubs hu where hu.id = current_setting('c08q.hub')::uuid) else current_setting('c08q.hub') || ':telegram' end, day, kind);
end $$;
-- claim exactly d (others parked), as in 99zb; leaves d 'leased' (outstanding)
create function pg_temp.claim(d uuid) returns void security definer language plpgsql as $$
declare cl jsonb;
begin
  update public.pq_deliveries set next_attempt_at = case when id = d then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000c7a11', true);
  cl := public.pq_claim_deliveries(current_setting('c08q.ws')::uuid, 6);
  if (cl -> 0 ->> 'delivery_id')::uuid is distinct from d then raise exception 'claim: not claimed (%)', cl; end if;
end $$;
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec)
select :'ws', k.kind, k.key, 1000, 1000, 1000 from (values ('channel', :'ch1'), ('bot', :'ch1'), ('platform', 'telegram')) k (kind, key)
on conflict (workspace_id, scope_kind, scope_key) do update set tokens = 1000, capacity = 1000, refill_per_sec = 1000, updated_at = now();
insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, project_id, dubai_day, cap) values (:'ws', 'fn12_project_day', :'proj', :'day', 5), (:'ws', 'fn12_project_day', :'proj', :'day'::date - 1, 5);
insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, hub_id, platform, dubai_day, cap) values (:'ws', 'platform', :'hub', 'telegram', :'day', 5);

-- 6a. VALID dynamic route via the existing CP04.1 setter (Owner); no CP08 data yet => legacy switch is unchanged
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'chx') as v0 \gset
reset role;
select pg_temp.ok((select route = 'dynamic' and channel_id = :'chx' and destination_id is not null from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj')), 'route is dynamic on the second channel (valid destination, binding intact)');
-- 99z deliberately leaves outcome_unknown / needs_manual deliveries in this project: the guard must see ALL four outstanding states
select pg_temp.ok((select count(*) > 0 from public.pq_deliveries where workspace_id = :'ws' and hub_id = :'hub' and state in ('leased', 'sending', 'outcome_unknown', 'needs_manual')), 'fixture: preexisting unresolved deliveries exist in the project HUB');
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format($$select public.set_sports_delivery_route(%L, %L, 'legacy')$$, :'ws', :'proj'), 'CP409', 'route switch denied while preexisting outcome_unknown/needs_manual deliveries are unresolved', 'route_switch_quota_in_use');
reset role;
-- settle via source-valid edges (outcome_unknown -> reconciled_sent, needs_manual -> cancelled; mock ids, no provider); rolled back with the suite
update public.pq_deliveries set state = 'reconciled_sent', external_post_id = 'mock-settle-' || id::text, completed_at = now() where workspace_id = :'ws' and hub_id = :'hub' and state = 'outcome_unknown';
update public.pq_deliveries set state = 'cancelled', completed_at = now() where workspace_id = :'ws' and hub_id = :'hub' and state = 'needs_manual';
select pg_temp.ok((select count(*) = 0 from public.pq_deliveries where workspace_id = :'ws' and hub_id = :'hub' and state in ('leased', 'sending', 'outcome_unknown', 'needs_manual')), 'fixture: zero outstanding deliveries across all four states');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj', 'legacy');
reset role;
select pg_temp.ok((select route = 'legacy' from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj')), 'route dynamic->legacy unchanged while the project has no CP08 evidence and nothing outstanding');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'chx');
reset role;

-- 6b. an outstanding (leased) delivery of the NON-route channel blocks the switch (aggregate by hubs.project_id); undone with the savepoint
savepoint s6b;
select pg_temp.nd(5001, :'ch1', :'var1', :'story', :'snap1', :'asset1') as dout \gset
select pg_temp.claim(:'dout');
select pg_temp.ok((select state = 'leased' from public.pq_deliveries where id = :'dout'), 'fixture: real claim leased the delivery');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format($$select public.set_sports_delivery_route(%L, %L, 'legacy')$$, :'ws', :'proj'), 'CP409', 'route switch denied: outstanding delivery of another channel in the project HUB', 'route_switch_quota_in_use');
rollback to savepoint s6b;
select pg_temp.as_user(:'owner');

-- 6b2. historical-only evidence (reservation for YESTERDAY, no same-day event, nothing outstanding): denied until the lock order is proven; undone with the savepoint
savepoint s6b2;
select pg_temp.nd(5005, :'ch1', :'var1', :'story', :'snap1', :'asset1') as dh \gset
select pg_temp.ev(:'dh', 1, :'proj', 'fn12_project_day', 'reserved', :'day'::date - 1);
select pg_temp.attempt(:'dh', 1);
select pg_temp.ev(:'dh', 1, :'proj', 'fn12_project_day', 'released_precall', :'day'::date - 1);
set role authenticated; select pg_temp.as_user(:'owner');
select pg_temp.denied(format($$select public.set_sports_delivery_route(%L, %L, 'legacy')$$, :'ws', :'proj'), 'CP409', 'route switch denied for historical CP08 data until C-12', 'route_switch_denied_unproven_lock');
reset role;
rollback to savepoint s6b2;
select pg_temp.as_user(:'owner');

-- 6c. quota events: accepted on a NON-route channel; project derived from hubs.project_id; wrong/foreign project, scope, predecessor denied
select pg_temp.nd(5002, :'ch1', :'var1', :'story', :'snap1', :'asset1') as d1 \gset
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'reserved', %L)$$, :'d1', :'proj_xws', :'day'), '23514', 'event: foreign-workspace project denied');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'reserved', %L)$$, :'d1', :'proj_other', :'day'), '23514', 'event: other project of the same workspace denied');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'reserved', %L::date + 7)$$, :'d1', :'proj', :'day'), '23514', 'event: scope/day without ledger row denied');
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'fn12_project_day', 'released_precall', %L)$$, :'d1', :'proj', :'day'), '23514', 'event: release without predecessor reservation denied');
-- reserve BEFORE the attempt exists (deferred FK), attempt inserted afterwards, same transaction
select pg_temp.ev(:'d1', 1, :'proj', 'fn12_project_day', 'reserved', :'day'::date);
select pg_temp.denied($$set constraints contentpilot_private.cp08_quota_events_attempt_fkey immediate$$, '23503', 'orphan reservation (no attempt) is refused when the deferred FK is checked');
select pg_temp.attempt(:'d1', 1);
set constraints contentpilot_private.cp08_quota_events_attempt_fkey immediate;
select pg_temp.ok(true, 'reserve-before-attempt accepted once the attempt exists (deferred FK)');
set constraints contentpilot_private.cp08_quota_events_attempt_fkey deferred;
select pg_temp.denied(format($$select pg_temp.ev(%L, 1, %L, 'platform', 'released_precall', %L)$$, :'d1', :'proj', :'day'), '23514', 'event: predecessor must be identical scope (reserved on another scope does not count)');
select pg_temp.ev(:'d1', 1, :'proj', 'fn12_project_day', 'released_precall', :'day'::date);
select pg_temp.ev(:'d1', 1, :'proj', 'fn12_project_day', 'reinstated_late_success', :'day'::date);
select pg_temp.denied(format($$delete from contentpilot_private.cp08_quota_events where delivery_id = %L$$, :'d1'), '42501', 'events are immutable (delete)');
select pg_temp.denied(format($$update contentpilot_private.cp08_quota_events set units = 1 where delivery_id = %L$$, :'d1'), '42501', 'events are immutable (update)');
select pg_temp.ok((select count(*) = 3 from contentpilot_private.cp08_quota_events where project_id = :'proj'), 'three events for the project on the non-route channel delivery');

-- 6d. late evidence: project derived + must equal the original event project; immutable
select pg_temp.denied(format($$insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (%L, %L, %L, %L, 1, %L, 'post-1', 'sent', 'duplicate_after_sent')$$, :'ws', :'hub', :'proj_other', :'d1', :'day'), '23514', 'evidence: other project denied');
-- Exercise the actual CHECK on valid bindings, including the 512-character boundary.
select pg_temp.denied(format($$insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (%L, %L, %L, %L, 1, %L, '', 'sent', 'duplicate_after_sent')$$, :'ws', :'hub', :'proj', :'d1', :'day'), '23514', 'evidence: empty external id denied');
select pg_temp.denied(format($$insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (%L, %L, %L, %L, 1, %L, repeat('a', 513), 'sent', 'duplicate_after_sent')$$, :'ws', :'hub', :'proj', :'d1', :'day'), '23514', 'evidence: 513-character external id denied');
select pg_temp.denied(format($$insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (%L, %L, %L, %L, 1, %L, 'post with space', 'sent', 'duplicate_after_sent')$$, :'ws', :'hub', :'proj', :'d1', :'day'), '23514', 'evidence: disallowed character denied');
savepoint evidence_max_length;
insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (:'ws', :'hub', :'proj', :'d1', 1, :'day', repeat('a', 512), 'sent', 'duplicate_after_sent');
select pg_temp.ok((select char_length(external_post_id) = 512 from public.cp08_abort_late_evidence where delivery_id = :'d1' and attempt_no = 1), 'evidence: 512-character external id accepted');
rollback to savepoint evidence_max_length;
release savepoint evidence_max_length;
insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind)
  values (:'ws', :'hub', :'proj', :'d1', 1, :'day', 'post-1', 'sent', 'duplicate_after_sent');
select pg_temp.denied($$update public.cp08_abort_late_evidence set external_post_id = 'x'$$, '42501', 'evidence immutable (update)');
select pg_temp.denied($$delete from public.cp08_abort_late_evidence$$, '42501', 'evidence immutable (delete)');

-- 6e. route guard with CP08 data: same-day (released, used=0) denies; another project's route is not affected (wrong-project noninterference)
select pg_temp.denied(format($$select public.set_sports_delivery_route(%L, %L, 'legacy')$$, :'ws', :'proj'), 'CP409', 'route switch denied after same-day events (released, used=0)', 'route_switch_quota_in_use');
select pg_temp.denied(format($$update public.hubs set project_id = %L where id = %L$$, :'proj_other', :'hub'), '23514', 'hub project association is immutable');
set role authenticated; select pg_temp.as_user(:'owner');
select public.set_sports_delivery_route(:'ws', :'proj_other', 'dynamic', :'chx');
select public.set_sports_delivery_route(:'ws', :'proj_other', 'legacy');
reset role;
select pg_temp.ok((select route = 'legacy' from contentpilot_private.sports_delivery_routes where (workspace_id, project_id) = (:'ws', :'proj_other')), 'another project switches freely: CP08 data of project A does not touch project B');
reset role;


-- 6f. approvals: exact binding, provenance, NULL loopholes, approved -> consumed on the exact delivery
create function pg_temp.apr(var uuid, rev integer, story uuid, ch uuid, snap uuid, sha text) returns uuid security definer language plpgsql as $$
declare v uuid;
begin
  insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
  values (current_setting('c08q.ws')::uuid, current_setting('c08q.hub')::uuid, var, rev, story, ch, 'telegram', snap, sha) returning id into v;
  return v;
end $$;
select pg_temp.denied(format($$select pg_temp.apr(%L, 1, %L, %L, %L, repeat('0', 64))$$, :'var1', :'story', :'ch1', :'snap1'), '23514', 'approval: wrong content hash denied');
select pg_temp.denied(format($$select pg_temp.apr(%L, 1, %L, %L, %L, %L)$$, :'var1', :'story', :'ch1', :'snapx', :'sha1'), '23514', 'approval: wrong snapshot denied');
select pg_temp.denied(format($$select pg_temp.apr(%L, 1, %L, %L, %L, %L)$$, :'var1', :'story', :'chx', :'snap1', :'sha1'), '23514', 'approval: wrong channel denied');
select pg_temp.apr(:'var1', 1, :'story', :'ch1', :'snap1', :'sha1') as ap \gset
select pg_temp.denied(format($$update public.cp08_approvals set status = 'consumed', approver_id = %L, revision_author_id = %L, self_approved = false, decided_at = now(), consumed_at = now() where id = %L$$, :'owner', :'dw', :'ap'), '23514', 'approval: pending -> consumed edge illegal');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'approved', approver_id = %L, revision_author_id = null, self_approved = false, decided_at = now() where id = %L$$, :'owner', :'ap'), '23514', 'approval: NULL revision author cannot be approved (no self-approval loophole)');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'approved', approver_id = %L, revision_author_id = %L, self_approved = false, decided_at = now() where id = %L$$, :'owner', :'owner', :'ap'), '23514', 'approval: self_approved flag must match approver = author');
update public.cp08_approvals set status = 'approved', approver_id = :'owner', revision_author_id = :'dw', self_approved = false, decided_at = now() where id = :'ap';
select pg_temp.denied(format($$update public.cp08_approvals set approver_id = %L where id = %L$$, :'dw', :'ap'), '23514', 'approval: provenance immutable once decided');
select pg_temp.denied(format($$update public.cp08_approvals set snapshot_id = %L where id = %L$$, :'snapx', :'ap'), '23514', 'approval: binding immutable');
select pg_temp.nd(5003, :'ch1', :'var1', :'story', :'snap1', :'asset1') as d3 \gset
select pg_temp.nd(5004, :'chx', :'varx', :'storyx', :'snapx', :'assetx') as dx \gset
select pg_temp.denied(format($$update public.cp08_approvals set status = 'consumed', consumed_by_delivery = %L, consumed_at = now() where id = %L$$, :'dx', :'ap'), '23514', 'approval: consume by a delivery of another channel/snapshot is refused');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'consumed', consumed_by_delivery = gen_random_uuid(), consumed_at = now() where id = %L$$, :'ap'), '23514', 'approval: consume by an unknown delivery is refused');
update public.cp08_approvals set status = 'consumed', consumed_by_delivery = :'d3', consumed_at = now() where id = :'ap';
select pg_temp.ok((select status = 'consumed' and consumed_by_delivery = :'d3' from public.cp08_approvals where id = :'ap'), 'approval: approved -> consumed on the exact matching delivery');
select pg_temp.denied(format($$update public.cp08_approvals set consumed_by_delivery = %L where id = %L$$, :'dx', :'ap'), '23514', 'approval: consumption immutable');
select pg_temp.denied(format($$update public.cp08_approvals set status = 'revoked' where id = %L$$, :'ap'), '23514', 'approval: consumed -> revoked edge illegal');
select pg_temp.denied($$delete from public.cp08_approvals$$, '42501', 'approvals cannot be deleted');

-- 6g. legitimate new objects: stops seeded inactive at insert; channel automation defaults Off and closed constraints; audit/stop reason closed
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_hub(:'ws', 'C08 Hub B', 'c08-hub-b') as hubb \gset
select public.create_channel(:'ws', :'hubb', 'telegram', 'B1', '-1006300000099') as chb \gset
select public.create_channel_group(:'ws', :'hubb', 'C08 Group B') as grpb \gset
reset role;
select pg_temp.ok((select count(*) = 1 from public.cp08_stops where hub_id = :'hubb' and scope_kind = 'group' and group_id = :'grpb' and not active and version = 1), 'new channel group gets one inactive stop at creation');
select pg_temp.ok((select count(*) = 1 from public.cp08_stops where hub_id = :'hubb' and scope_kind = 'hub' and not active and version = 1)
  and (select count(*) = 1 from public.cp08_stops where hub_id = :'hubb' and scope_kind = 'channel' and not active and version = 1), 'new HUB and new channel get one inactive stop each at creation');
-- N-15: a NEW HUB/channel inherits nothing: no config row (absent = Off / not participating), no send-switch row (absent = send denied), no credential, no Auto from any other object
select pg_temp.ok(not exists (select 1 from public.cp08_channel_automation where hub_id = :'hubb') and not exists (select 1 from contentpilot_private.cp08_hub_settings where hub_id = :'hubb'), 'N-15: new HUB/channel have no automation config or send-switch row');
select pg_temp.ok((select credential_status = 'none' and credential_version = 0 from public.social_channels where id = :'chb') and not exists (select 1 from public.channel_credentials where channel_id = :'chb'), 'N-15: new channel has no credential');
insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id) values (:'ws', :'hubb');
select pg_temp.ok((select not send_enabled from contentpilot_private.cp08_hub_settings where hub_id = :'hubb'), 'N-15: a new HUB send switch defaults to send_enabled = false');
insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id) values (:'ws', :'hubb', :'chb');
select pg_temp.ok((select not participates and configured_mode = 'off' and not auto_persistent_opt_in and daily_quota = 0 and version = 1 and window_start_min is null from public.cp08_channel_automation where channel_id = :'chb'), 'channel automation defaults: Off, not participating, no opt-in, quota 0, version 1');
select pg_temp.denied(format($$update public.cp08_channel_automation set configured_mode = 'auto', version = 2 where channel_id = %L$$, :'chb'), '23514', 'channel config: Auto without participation refused');
select pg_temp.denied(format($$update public.cp08_channel_automation set participates = true, configured_mode = 'semi', auto_persistent_opt_in = true, version = 2 where channel_id = %L$$, :'chb'), '23514', 'channel config: persistent opt-in needs Auto');
select pg_temp.denied(format($$update public.cp08_channel_automation set window_start_min = 60, version = 2 where channel_id = %L$$, :'chb'), '23514', 'channel config: one-sided schedule window refused');
select pg_temp.denied(format($$update public.cp08_channel_automation set daily_quota = 5 where channel_id = %L$$, :'chb'), '23514', 'channel config: version must advance by one');
update public.cp08_channel_automation set participates = true, configured_mode = 'auto', auto_persistent_opt_in = true, window_start_min = 60, window_end_min = 600, days_mask = 127, daily_quota = 5, version = 2 where channel_id = :'chb';
select pg_temp.ok((select version = 2 and auto_persistent_opt_in from public.cp08_channel_automation where channel_id = :'chb'), 'channel config: explicit opt-in + scope/version accepted');
select pg_temp.denied(format($$update public.cp08_channel_automation set channel_id = %L, version = 3 where channel_id = %L$$, :'ch1', :'chb'), '23514', 'channel config: identity immutable');
select pg_temp.denied(format($$update public.cp08_stops set reason_code = 'sk-live-abc', version = version + 1 where hub_id = %L and scope_kind = 'hub'$$, :'hubb'), '23514', 'stop reason: free text / token canary refused');
select pg_temp.denied($$insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action) select workspace_id, id, 'sk-live-abc' from public.hubs limit 1$$, '23514', 'audit action: canary outside the closed vocabulary refused');
select pg_temp.denied($$insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action, detail) select workspace_id, id, 'stop_set', '{"code":"sk-live-1"}' from public.hubs limit 1$$, '23514', 'audit detail: canary refused');
insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action, detail) select workspace_id, id, 'stop_set', '{"code":"stop_set"}' from public.hubs limit 1;
select pg_temp.denied($$update contentpilot_private.cp08_audit_log set action = 'stop_cleared'$$, '42501', 'audit is immutable');

-- 6h. roles + RLS (fixture roles): owner/manager read approvals + evidence; viewer reads stops only; no-grant member, other-HUB scope and strangers read nothing; no API write
create function pg_temp.counts() returns text language sql as $$
  select (select count(*) from public.cp08_stops where hub_id = current_setting('c08q.hub')::uuid)::text || '/' || (select count(*) from public.cp08_approvals)::text || '/'
      || (select count(*) from public.cp08_abort_late_evidence)::text || '/' || (select count(*) from public.cp08_stops where hub_id = current_setting('c08q.hubb')::uuid)::text $$;
select set_config('c08q.hubb', :'hubb', false);
grant execute on function pg_temp.counts() to public;
set role authenticated;
select pg_temp.as_user(:'owner');
select pg_temp.ok(split_part(pg_temp.counts(), '/', 1)::int >= 3 and split_part(pg_temp.counts(), '/', 2)::int >= 1 and split_part(pg_temp.counts(), '/', 3)::int >= 1 and split_part(pg_temp.counts(), '/', 4)::int = 3, 'owner reads stops (both HUBs), approvals and evidence');
select pg_temp.as_user(:'mgr');
select pg_temp.ok(split_part(pg_temp.counts(), '/', 1)::int >= 3 and split_part(pg_temp.counts(), '/', 2)::int >= 1 and split_part(pg_temp.counts(), '/', 3)::int >= 1 and split_part(pg_temp.counts(), '/', 4)::int = 0, 'HUB manager reads approvals + evidence of its HUB, nothing of the other HUB');
select pg_temp.as_user(:'viewer');
select pg_temp.ok(split_part(pg_temp.counts(), '/', 1)::int >= 3 and split_part(pg_temp.counts(), '/', 2)::int = 0 and split_part(pg_temp.counts(), '/', 3)::int = 0 and split_part(pg_temp.counts(), '/', 4)::int = 0, 'HUB viewer reads stops only (no approvals / evidence)');
select pg_temp.as_user(:'nw');
select pg_temp.ok(pg_temp.counts() = '0/0/0/0', 'member without HUB grant reads nothing');
select pg_temp.as_user(:'gw');
select pg_temp.ok(pg_temp.counts() = '0/0/0/0', 'generation worker (no HUB manager/viewer grant) reads nothing');
reset role;
set role anon;
select pg_temp.denied($$select count(*) from public.cp08_stops$$, '42501', 'anon cannot read stops');
reset role;
set role service_role;
select pg_temp.denied($$select count(*) from public.cp08_approvals$$, '42501', 'service_role cannot read approvals');
select pg_temp.denied($$select count(*) from contentpilot_private.cp08_quota_events$$, '42501', 'service_role cannot read private quota events');
reset role;
set role authenticated;
select pg_temp.as_user(:'stranger');
select pg_temp.ok(pg_temp.counts() = '0/0/0/0', 'user outside the workspace reads nothing');
select pg_temp.as_user(:'owner');
select pg_temp.denied($$update public.cp08_stops set active = true$$, '42501', 'API role cannot write stops');
select pg_temp.denied($$insert into public.cp08_approvals (workspace_id) values (gen_random_uuid())$$, '42501', 'API role cannot insert approvals');
select pg_temp.denied($$insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id) values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid())$$, '42501', 'API role cannot write channel configuration');
select pg_temp.denied($$select count(*) from contentpilot_private.cp08_quota_events$$, '42501', 'API role cannot read private quota events');
select pg_temp.denied($$select count(*) from contentpilot_private.cp08_hub_settings$$, '42501', 'API role cannot read the send switch');
reset role;
rollback;
