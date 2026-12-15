\set ON_ERROR_STOP on
-- CP07 N-3 / C-3 (fixture ns c7a, runs after 99x on committed data): pq_supersede_revision. Disposable database only.
-- New variant revisions are real rows (cloned from revision 1: same selection/snapshot/asset, real FKs and triggers, qc_pass outcome via cv_add_outcome);
-- the only direct edit is the active_revision pointer move that CP06's activate RPC performs (99v does the same for its H1 cases).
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
create function pg_temp.st(d uuid) returns text language sql as $$ select state from public.pq_deliveries where id = d $$;
create function pg_temp.rev(d uuid) returns integer language sql as $$ select revision from public.pq_deliveries where id = d $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set gw '00000000-0000-0000-0000-0000000c7a12'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as ch2 from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' \gset
select id as var2 from public.cv_variants where channel_id = :'ch2' \gset
select story_id as story from public.cv_variants where id = :'var1' \gset
select set_config('c07y.ws', :'ws', false), set_config('c07y.hub', :'hub', false), set_config('c07y.story', :'story', false),
  set_config('c07y.ch1', :'ch1', false), set_config('c07y.ch2', :'ch2', false), set_config('c07y.var1', :'var1', false), set_config('c07y.var2', :'var2', false);

-- a new revision n of variant w (1|2): clone of revision 1 with its own text, qc_pass outcome, optional image binding, then the pointer moves (active = n)
create function pg_temp.bump(w integer, n integer, with_binding boolean) returns void language plpgsql as $$
declare vr uuid := current_setting('c07y.var' || w)::uuid; ws uuid := current_setting('c07y.ws')::uuid; hb uuid := current_setting('c07y.hub')::uuid; r public.cv_variant_revisions; t text := 'c7a supersede text ' || w || '/' || n;
begin
  select * into r from public.cv_variant_revisions where variant_id = vr and revision = 1;
  insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, rendered_text, segments, content_sha256, qc_code_version)
  values (ws, hb, vr, n, r.story_id, r.channel_id, r.selection_id, r.snapshot_id, 'human_edit', t, '[]'::jsonb, encode(sha256(convert_to(t, 'UTF8')), 'hex'), r.qc_code_version);
  if with_binding then
    insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
    select ws, hb, vr, n, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id = vr and b.revision = 1;
  end if;
  perform contentpilot_private.cv_add_outcome(ws, hb, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, vr, n);
  update public.cv_variants set active_revision = n, pointer_seq = pointer_seq + 1 where id = vr;
end $$;
-- a delivery of variant w at its ACTIVE revision, epoch e, walked through valid edges to `target`: held | queued | sending | unknown | sent
create function pg_temp.mk(e integer, w integer, target text) returns uuid language plpgsql as $$
declare v_id uuid; ws uuid := current_setting('c07y.ws')::uuid; hb uuid := current_setting('c07y.hub')::uuid; vr uuid := current_setting('c07y.var' || w)::uuid;
  v public.cv_variants; r public.cv_variant_revisions; b public.cv_variant_asset_bindings;
begin
  select * into v from public.cv_variants where id = vr;
  select * into r from public.cv_variant_revisions where variant_id = vr and revision = v.active_revision;
  select * into b from public.cv_variant_asset_bindings where variant_id = vr and revision = v.active_revision;
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (ws, hb, v.story_id, v.channel_id, 'telegram', vr, e, v.active_revision, r.snapshot_id, b.asset_id, b.spec_key, 1,
    encode(sha256(convert_to(ws::text || '|' || hb::text || '|' || v.story_id::text || '|' || v.channel_id::text || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  if target = 'held' then return v_id; end if;
  update public.pq_deliveries set state = 'queued' where id = v_id;
  if target = 'queued' then return v_id; end if;
  update public.pq_deliveries set state = 'leased' where id = v_id;
  update public.pq_deliveries set state = 'sending', attempt_count = 1 where id = v_id;
  insert into public.pq_delivery_attempts (workspace_id, hub_id, delivery_id, attempt_no, variant_id, revision) values (ws, hb, v_id, 1, vr, v.active_revision);
  if target = 'unknown' then update public.pq_deliveries set state = 'outcome_unknown' where id = v_id;
  elsif target = 'sent' then
    update public.pq_delivery_attempts set outcome = 'sent', external_post_id = 'ext-' || v_id::text, ended_at = now() where delivery_id = v_id and attempt_no = 1;
    update public.pq_deliveries set state = 'sent', external_post_id = 'ext-' || v_id::text, completed_at = now() where id = v_id;
  elsif target <> 'sending' then raise exception 'bad target';
  end if;
  return v_id;
end $$;

set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;

-- A. principals, Off, input -------------------------------------------------------------------------------------------------------------------------
set role authenticated; select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.pq_supersede_revision(%L)', :'var2'), '42501', 'Y0 a stranger cannot supersede');
select pg_temp.as_user(:'gw');
select pg_temp.denied(format('select public.pq_supersede_revision(%L)', :'var2'), '42501', 'Y0b the generation worker cannot supersede');
select pg_temp.as_user(:'dw');
select pg_temp.denied('select public.pq_supersede_revision(null)', '22023', 'Y0c null variant is invalid');
select pg_temp.denied('select public.pq_supersede_revision(gen_random_uuid())', '42501', 'Y0d an unknown variant is indistinguishable from a forbidden one');
reset role;
select pg_temp.check_mode(not has_function_privilege('anon', 'public.pq_supersede_revision(uuid)', 'execute'), 'Y0e anon cannot execute it');
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', false); reset role;
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_supersede_revision(%L)', :'var2'), 'CP701', 'Y1 class N: blocked when the HUB is Off');
reset role;
set role authenticated; select pg_temp.as_user(:'owner'); select public.set_pq_hub_enabled(:'ws', :'hub', true); reset role;

-- B. queued -> held on the new revision, idempotent --------------------------------------------------------------------------------------------------
select pg_temp.bump(2, 2, true);
select pg_temp.mk(500, 2, 'queued') as q1 \gset
select pg_temp.bump(2, 3, true);
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var2') as r1 \gset
reset role;
select pg_temp.check_mode(pg_temp.st(:'q1') = 'held' and pg_temp.rev(:'q1') = 3 and (select held_reason = 'revision_superseded' and attempt_count = 0 from public.pq_deliveries where id = :'q1'),
  'Y2 queued job follows the new revision and returns to held (CP08 must release again), no attempt');
select pg_temp.check_mode((select snapshot_id = (select snapshot_id from public.cv_variant_revisions where variant_id = :'var2' and revision = 3) from public.pq_deliveries where id = :'q1')
  and exists (select 1 from jsonb_array_elements(:'r1'::jsonb->'deliveries') e where e->>'delivery_id' = :'q1' and e->>'result' = 'superseded'), 'Y2b identity columns moved with the revision; result reports it');
select pg_temp.check_mode((select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_supersede_revision' and detail->>'delivery_id' = :'q1' and detail->>'new_revision' = '3'), 'Y2c audited once');
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var2') as r1b \gset
reset role;
select pg_temp.check_mode(exists (select 1 from jsonb_array_elements(:'r1b'::jsonb->'deliveries') e where e->>'delivery_id' = :'q1' and e->>'result' = 'unchanged')
  and (select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_supersede_revision' and detail->>'delivery_id' = :'q1'), 'Y2d idempotent: second call changes and audits nothing');
select pg_temp.check_mode((select count(*) = 1 from public.pq_deliveries where variant_id = :'var2' and story_id = :'story' and repost_epoch = 500), 'Y2e still exactly one job for the logical key (D-2: no second job)');

-- C. leased: the old token dies (C-3 sequential order: supersede first => begin_send gets stale_lease, 0 attempts) -----------------------------------
select pg_temp.mk(501, 2, 'queued') as l1 \gset
update public.pq_deliveries set next_attempt_at = case when id = :'l1' then now() - interval '1 minute' else now() + interval '1 hour' end where state = 'queued';
set role authenticated; select pg_temp.as_user(:'dw');
select (j->0->>'lease_token') as tok, (j->0->>'fence') as fnc from (select public.pq_claim_deliveries(:'ws', 6) j) s \gset
reset role;
select pg_temp.check_mode(pg_temp.st(:'l1') = 'leased' and :'tok' is not null, 'Y3 fixture: the job is leased under revision 3');
select pg_temp.bump(2, 4, true);
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var2');
reset role;
select pg_temp.check_mode(pg_temp.st(:'l1') = 'held' and pg_temp.rev(:'l1') = 4 and (select fence > :'fnc'::bigint from contentpilot_private.pq_leases where delivery_id = :'l1'), 'Y3b leased job held on revision 4, fence moved on');
set role authenticated; select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_begin_send(%L, %L, %s)', :'l1', :'tok', :'fnc'), 'CP710', 'Y3c the old lease token cannot begin_send after supersede (0 sends of the old revision)');
reset role;
select pg_temp.check_mode((select count(*) = 0 from public.pq_delivery_attempts where delivery_id = :'l1'), 'Y3d no attempt exists');

-- D. never touch sending / unknown / sent (N-3): refuse, keep every fact, no second job -----------------------------------------------------------------
select pg_temp.bump(1, 2, true);
select pg_temp.mk(510, 1, 'sending') as s1 \gset
select pg_temp.mk(511, 1, 'unknown') as s2 \gset
select pg_temp.mk(512, 1, 'sent') as s3 \gset
select pg_temp.bump(1, 3, true);
select count(*) as n_before from public.pq_deliveries where variant_id = :'var1' \gset
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var1') as r2 \gset
reset role;
select pg_temp.check_mode(pg_temp.st(:'s1') = 'sending' and pg_temp.st(:'s2') = 'outcome_unknown' and pg_temp.st(:'s3') = 'sent'
  and (select count(*) = 3 from public.pq_deliveries where id in (:'s1', :'s2', :'s3') and revision = 2),
  'Y4 sending / outcome_unknown / sent keep state and revision (never a second send)');
select pg_temp.check_mode((select count(*) = 3 from jsonb_array_elements(:'r2'::jsonb->'deliveries') e where e->>'delivery_id' in (:'s1', :'s2', :'s3') and e->>'result' = 'refused'), 'Y4b each is reported refused');
select pg_temp.check_mode((select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'s2' and ended_at is null and outcome = 'unknown')
  and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'s1') and (select count(*) = 1 from public.pq_delivery_attempts where delivery_id = :'s3' and outcome = 'sent'),
  'Y4c unresolved-sender evidence untouched (open unknown attempt stays open)');
select pg_temp.check_mode((select count(*) = :'n_before' from public.pq_deliveries where variant_id = :'var1'), 'Y4d no delivery was created');
select pg_temp.check_mode(not exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_supersede_revision' and detail->>'delivery_id' in (:'s1', :'s2', :'s3')), 'Y4e refusals change nothing, so nothing is audited as superseded');

-- E. fail closed: a revision without a complete image handoff keeps the old identity and is held ---------------------------------------------------------
select pg_temp.mk(502, 2, 'queued') as f1 \gset
select pg_temp.bump(2, 5, false);
set role authenticated; select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var2');
reset role;
select pg_temp.check_mode(pg_temp.st(:'f1') = 'held' and pg_temp.rev(:'f1') = 4 and (select held_reason = 'h1_stale' from public.pq_deliveries where id = :'f1'), 'Y5 no handoff for the new revision: held(h1_stale), old identity kept (never sendable)');
select pg_temp.check_mode(exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_supersede_revision' and detail->>'delivery_id' = :'f1' and detail->>'complete' = 'false'), 'Y5b audited as incomplete');

-- Z. restore: later suites (concurrency) expect revision 1 active and latest qc_pass, as the earlier fixtures left it
select contentpilot_private.cv_add_outcome(r.workspace_id, r.hub_id, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, r.variant_id, 1)
  from public.cv_variant_revisions r where r.variant_id in (:'var1', :'var2') and r.revision = 1;
update public.cv_variants set active_revision = 1, pointer_seq = pointer_seq + 1 where id in (:'var1', :'var2');
select pg_temp.check_mode((select count(*) = 2 from public.cv_variants where id in (:'var1', :'var2') and active_revision = 1), 'Z0 fixture restored: both variants active at revision 1');
