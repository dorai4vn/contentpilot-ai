\set ON_ERROR_STOP on
-- CP08 phase 2 (design §5.2, §6.4 G1-G3, §7, §15 P-3/P-4/P-7/N-3/DR-6/AB-3; fixture ns c7a on committed CP07 data, runs after 99zc). Disposable database only; no network/provider/credential.
-- ONE transaction ending in ROLLBACK: the release-hook test double and every fixture row never outlive it, so the DENY stubs are intact for all later suites.
-- Real race tests (two sessions, both orders, 20 fast / 200 full rounds): tests/db/concurrency/cp08_phase2_approvals.sh.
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
create function pg_temp.ast(a uuid) returns text language sql as $$ select status from public.cp08_approvals where id = a $$;
create function pg_temp.dst(d uuid) returns text language sql as $$ select state from public.pq_deliveries where id = d $$;
-- disposable-DB double of the CP08 RELEASE hook (never the send hook)
create function pg_temp.rel(expr text) returns void language plpgsql as $$
begin
  if expr like 'raise:%' then
    execute format($f$create or replace function contentpilot_private.pq_release_authorization(p_delivery_id uuid) returns text language plpgsql stable security definer set search_path = '' as $b$ begin raise exception 'hook failure' using errcode = %L; end $b$ $f$, substr(expr, 7));
  else
    execute format($f$create or replace function contentpilot_private.pq_release_authorization(p_delivery_id uuid) returns text language sql stable security definer set search_path = '' as $b$ select %s::text $b$ $f$, expr);
  end if;
end $$;

\set ws 'c7a00000-0000-0000-0000-000000000001'
\set owner '00000000-0000-0000-0000-0000000c7a01'
\set mgr '00000000-0000-0000-0000-0000000c7a02'
\set viewer '00000000-0000-0000-0000-0000000c7a03'
\set dw '00000000-0000-0000-0000-0000000c7a11'
\set stranger '00000000-0000-0000-0000-0000000c7a14'
reset role;
select id as hub from public.hubs where workspace_id = :'ws' and name = 'C07 Hub' \gset
select (array_agg(id order by name))[1] as ch1, (array_agg(id order by name))[2] as chx from public.social_channels where hub_id = :'hub' \gset
select id as var1 from public.cv_variants where channel_id = :'ch1' order by id limit 1 \gset
select id as varx from public.cv_variants where channel_id = :'chx' order by id limit 1 \gset
select story_id as story, snapshot_id as snap1, content_sha256 as sha1, selection_id as sel1 from public.cv_variant_revisions where variant_id = :'var1' and revision = 1 \gset
select snapshot_id as snapx from public.cv_variant_revisions where variant_id = :'varx' and revision = 1 \gset
select asset_id as asset1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = 1 \gset
select set_config('c08r.ws', :'ws', false), set_config('c08r.hub', :'hub', false), set_config('c08r.story', :'story', false), set_config('c08r.asset', :'asset1', false),
  set_config('c08r.ch1', :'ch1', false), set_config('c08r.var1', :'var1', false), set_config('c08r.snap1', :'snap1', false), set_config('c08r.sel1', :'sel1', false);
select pg_temp.ok((select active_revision = 1 from public.cv_variants where id = :'var1') and :'snapx' <> :'snap1' and :'chx' <> :'ch1', 'fixtures: variant active at revision 1, second channel/snapshot resolved');
select pg_temp.ok((select s.requested_by = :'mgr'::uuid from public.cv_selections s where s.id = :'sel1') and (select kind = 'generated' from public.cv_variant_revisions where variant_id = :'var1' and revision = 1),
  'fixtures: revision 1 is generated and its requester (source of the author) is the manager');
-- snapshots of the baseline (for the "no side effects" and "exact restore" checks)
select count(*) as n_attempts from public.pq_delivery_attempts \gset
select count(*) as n_leases from contentpilot_private.pq_leases \gset
select count(*) as n_events from contentpilot_private.cp08_quota_events \gset
select md5(p.prosrc) as send_md5, p.proacl::text as send_acl from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure \gset
select md5(p.prosrc) as rel_md5, p.proacl::text as rel_acl from pg_proc p where p.oid = 'contentpilot_private.pq_release_authorization(uuid)'::regprocedure \gset
select set_config('cp08.rel_def', pg_get_functiondef('contentpilot_private.pq_release_authorization(uuid)'::regprocedure), false);
select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', true);

-- A. catalog / ACL / stubs -------------------------------------------------------------------------------------------------------------------
select pg_temp.ok((select count(*) = 6 and bool_and(p.prosecdef) and bool_and(p.proconfig = array['search_path=""']) from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname in ('cp08_request_approval', 'cp08_approve', 'cp08_approve_bulk', 'cp08_reject_approval', 'cp08_revoke_approval', 'pq_release')), 'A1 six phase-2 RPCs: SECURITY DEFINER, search_path pinned');
select pg_temp.ok((select bool_and(has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('service_role', p.oid, 'execute')
      and not exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0))
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('cp08_request_approval', 'cp08_approve', 'cp08_approve_bulk', 'cp08_reject_approval', 'cp08_revoke_approval', 'pq_release', 'pq_supersede_revision')),
  'A2 authenticated executes the RPCs; no anon/PUBLIC/service_role (supersede ACL unchanged)');
select pg_temp.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'contentpilot_private'::regnamespace and p.proname in ('cp08_approval_audit', 'cp08_approval_close', 'cp08_revoke_stale_on_pointer')
    and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute'))), 'A3 private helpers are not executable by API roles');
select pg_temp.ok(contentpilot_private.pq_send_authorization(gen_random_uuid()) = 'deny:cp08_not_installed' and contentpilot_private.pq_release_authorization(gen_random_uuid()) = 'deny:cp08_not_installed',
  'A4 BOTH hooks are still the exact DENY stubs');
select pg_temp.ok(exists (select 1 from pg_proc p where p.proname = 'pq_release' and p.prosrc ~ 'dr5_recoverable_allowlist' and p.prosrc ~ 'attempts_exhausted'), 'A5 pq_release carries the DR-5 allowlist + hard cap');
select pg_temp.ok((select p.prosrc ~ 'hub_access_role' and p.prosrc !~* 'service_role' from pg_proc p where p.proname = 'cp08_approve'), 'A6 approve uses the existing HUB role gate; no service_role');

-- B. request ---------------------------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.cp08_request_approval(%L, 1)', :'var1'), '42501', 'B1 a HUB viewer cannot request an approval');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.cp08_request_approval(%L, 1)', :'var1'), '42501', 'B2 the delivery worker is not a manager');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.cp08_request_approval(%L, 1)', :'var1'), '42501', 'B3 a stranger cannot request');
select pg_temp.denied(format('select public.cp08_request_approval(%L, 1)', gen_random_uuid()), '42501', 'B3b unknown variant = same 42501 (no existence oracle)');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.cp08_request_approval(%L, 0)', :'var1'), '22023', 'B4 invalid revision');
select pg_temp.ok((public.cp08_request_approval(:'var1', 101) ->> 'reason') = 'revision_not_active', 'B5 a non-active revision is refused');
select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', false);
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.cp08_request_approval(%L, 1)', :'var1'), 'CP701', 'B6 CP07 Off => feature_disabled');
select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', true);
select pg_temp.as_user(:'mgr');
select public.cp08_request_approval(:'var1', 1) ->> 'approval_id' as a1 \gset
select pg_temp.ok((select (workspace_id, hub_id, variant_id, revision, story_id, channel_id, snapshot_id, content_sha256, status, platform)
                         = (:'ws'::uuid, :'hub'::uuid, :'var1'::uuid, 1, :'story'::uuid, :'ch1'::uuid, :'snap1'::uuid, :'sha1', 'pending', 'telegram') from public.cp08_approvals where id = :'a1'),
  'B7 request: every binding is derived server-side from the revision (variant/revision/channel/snapshot/hash/platform), status pending');
select pg_temp.ok((public.cp08_request_approval(:'var1', 1) ->> 'result') = 'exists' and (select count(*) from public.cp08_approvals where variant_id = :'var1') = 1, 'B8 a second request while one is live is idempotent (one row)');

-- C. approve: negatives, provenance, terminal immutability -----------------------------------------------------------------------------------
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.cp08_approve(%L, 1, %L, %L, %L)', :'a1', :'ch1', :'snap1', :'sha1'), '42501', 'C1 a viewer cannot approve');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.cp08_approve(%L, 1, %L, %L, %L)', :'a1', :'ch1', :'snap1', :'sha1'), '42501', 'C2 the delivery worker cannot approve');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.cp08_approve(%L, 1, %L, %L, %L)', :'a1', :'ch1', :'snap1', :'sha1'), '42501', 'C3 a stranger / IDOR cannot approve');
select pg_temp.as_user(:'owner');
select pg_temp.denied(format('select public.cp08_approve(%L, 1, %L, %L, %L)', gen_random_uuid(), :'ch1', :'snap1', :'sha1'), '42501', 'C3b unknown approval id = 42501 (same as foreign)');
select (public.cp08_approve(:'a1', 2, :'ch1', :'snap1', :'sha1') ->> 'reason') as r1,
       (public.cp08_approve(:'a1', 1, :'chx', :'snap1', :'sha1') ->> 'reason') as r2,
       (public.cp08_approve(:'a1', 1, :'ch1', :'snapx', :'sha1') ->> 'reason') as r3,
       (public.cp08_approve(:'a1', 1, :'ch1', :'snap1', repeat('0', 64)) ->> 'reason') as r4,
       (public.cp08_approve(:'a1', null, null, null, null) ->> 'reason') as r5 \gset
select pg_temp.ok((:'r1', :'r2', :'r3', :'r4', :'r5') = ('binding_mismatch', 'binding_mismatch', 'binding_mismatch', 'binding_mismatch', 'binding_mismatch') and pg_temp.ast(:'a1') = 'pending'
  and (select approver_id is null and decided_at is null from public.cp08_approvals where id = :'a1'), 'C4 wrong revision / destination / snapshot / hash / nulls => binding_mismatch, 0 writes');
-- owner approves a revision the MANAGER requested: independent, self_approved = false
select public.cp08_approve(:'a1', 1, :'ch1', :'snap1', :'sha1') ->> 'result' as res \gset
select pg_temp.ok(:'res' = 'approved' and (select (status, approver_id, revision_author_id, self_approved) = ('approved', :'owner'::uuid, :'mgr'::uuid, false) from public.cp08_approvals where id = :'a1'),
  'C5 approve: approver = actor, author derived from the generation requester, self_approved=false (all server-side)');
select pg_temp.ok((select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'cp08_approval_approved' and (detail ->> 'approval_id') = :'a1' and (detail ->> 'self_approved') = 'false'
      and (detail ->> 'approver_id') = :'owner' and (detail ->> 'revision_author_id') = :'mgr' and not (detail ? 'rendered_text') and pg_column_size(detail) < 2048)
  and exists (select 1 from contentpilot_private.cp08_audit_log where action = 'approval_decided' and detail = '{"to_state":"approved","kind":"approved","mode":"semi"}' and actor_id = :'owner'), 'C6 committed audit rows with ids + self flag, no content');
select pg_temp.ok((public.cp08_approve(:'a1', 1, :'ch1', :'snap1', :'sha1') ->> 'reason') = 'not_pending', 'C7 approve is not repeatable (terminal for approve)');
select pg_temp.denied(format($q$update public.cp08_approvals set approver_id = %L where id = %L$q$, :'viewer', :'a1'), '23514', 'C8 provenance is immutable once decided');
select pg_temp.denied(format($q$update public.cp08_approvals set status = 'pending' where id = %L$q$, :'a1'), '23514', 'C8b approved can never go back to pending');
select pg_temp.as_user(:'mgr');
select public.cp08_revoke_approval(:'a1') ->> 'result' as res \gset
select pg_temp.ok(:'res' = 'revoked' and pg_temp.ast(:'a1') = 'revoked' and (select decided_at is not null and approver_id = :'owner'::uuid from public.cp08_approvals where id = :'a1'), 'C9 manager revokes an approved approval (provenance of the approval is kept)');
select pg_temp.ok((public.cp08_revoke_approval(:'a1') ->> 'reason') = 'not_open' and (public.cp08_reject_approval(:'a1') ->> 'reason') = 'not_open'
  and (public.cp08_approve(:'a1', 1, :'ch1', :'snap1', :'sha1') ->> 'reason') = 'not_pending', 'C10 revoked is terminal: no re-revoke / reject / approve (no resurrection)');
select pg_temp.denied(format($q$update public.cp08_approvals set status = 'approved' where id = %L$q$, :'a1'), '23514', 'C10b trigger: revoked -> approved illegal');
-- fresh request after a terminal row = a NEW row; the manager approving what he requested is a self-approval (OD-2) after QC
select public.cp08_request_approval(:'var1', 1) ->> 'approval_id' as a2 \gset
select pg_temp.ok(:'a2' <> :'a1', 'C11 re-request after revoke creates a new approval row (the old one stays revoked)');
select public.cp08_approve(:'a2', 1, :'ch1', :'snap1', :'sha1') ->> 'result' as res \gset
select pg_temp.ok(:'res' = 'approved' and (select (approver_id, revision_author_id, self_approved) = (:'mgr'::uuid, :'mgr'::uuid, true) from public.cp08_approvals where id = :'a2')
  and exists (select 1 from contentpilot_private.pq_audit_log where action = 'cp08_approval_approved' and (detail ->> 'approval_id') = :'a2' and (detail ->> 'self_approved') = 'true'),
  'C12 OD-2: self-approval after independent qc_pass is allowed, self_approved=true is audited');
select public.cp08_revoke_approval(:'a2');
select public.cp08_request_approval(:'var1', 1) ->> 'approval_id' as a3 \gset
select pg_temp.ok((public.cp08_reject_approval(:'a3') ->> 'result') = 'rejected' and pg_temp.ast(:'a3') = 'rejected' and (public.cp08_approve(:'a3', 1, :'ch1', :'snap1', :'sha1') ->> 'reason') = 'not_pending',
  'C13 reject is terminal; approve of a rejected approval is refused');
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.cp08_reject_approval(%L)', :'a3'), '42501', 'C14 a viewer cannot reject');
select pg_temp.denied(format('select public.cp08_revoke_approval(%L)', :'a3'), '42501', 'C14b a viewer cannot revoke');

-- D. QC gate + author source (a revision built like CP06/99y: new row, own text; human_edit has NO recorded author) ----------------------
reset role;
create function pg_temp.bump(n integer, qc boolean, kind text) returns void language plpgsql as $$
declare vr uuid := current_setting('c08r.var1')::uuid; ws uuid := current_setting('c08r.ws')::uuid; hb uuid := current_setting('c08r.hub')::uuid; r public.cv_variant_revisions; t text := 'c08 phase2 text ' || n;
begin
  select * into r from public.cv_variant_revisions where variant_id = vr and revision = 1;
  insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, rendered_text, segments, content_sha256, qc_code_version)
  values (ws, hb, vr, n, r.story_id, r.channel_id, r.selection_id, r.snapshot_id, kind, t, '[]'::jsonb, encode(sha256(convert_to(t, 'UTF8')), 'hex'), r.qc_code_version);
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
    select ws, hb, vr, n, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id = vr and b.revision = 1;
  if qc then perform contentpilot_private.cv_add_outcome(ws, hb, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, vr, n); end if;
  perform contentpilot_private.cv_set_active_revision(vr, (select pointer_seq from public.cv_variants where id = vr), n); -- the real CP06 pointer writer
end $$;
-- the pending approval of revision 1 must be revoked by the supersede below; revision 2 = human_edit WITHOUT QC first
select pg_temp.as_user(:'mgr');
select public.cp08_request_approval(:'var1', 1) ->> 'approval_id' as a4 \gset
reset role;
-- D/G keep exercising the defence-in-depth path (stale live row left by a raw pointer write is refused by approve and revoked by supersede): the H2 pointer trigger is
-- disabled for that stretch only and re-enabled before section H2 below (which proves the trigger itself).
alter table public.cv_variants disable trigger cv_variants_cp08_revoke_stale;
select pg_temp.bump(101, false, 'human_edit');
select pg_temp.as_user(:'mgr');
select pg_temp.ok((public.cp08_approve(:'a4', 1, :'ch1', :'snap1', :'sha1') ->> 'reason') = 'revision_not_active' and pg_temp.ast(:'a4') = 'pending', 'D1 approve of the OLD revision after the pointer moved => revision_not_active, 0 writes');
select public.cp08_request_approval(:'var1', 101) ->> 'approval_id' as b1 \gset
select (select content_sha256 from public.cv_variant_revisions where variant_id = :'var1' and revision = 101) as sha2 \gset
select pg_temp.ok((public.cp08_approve(:'b1', 101, :'ch1', :'snap1', :'sha2') ->> 'reason') = 'qc_required' and pg_temp.ast(:'b1') = 'pending', 'D2 P-7: self/any approval before qc_pass => qc_required, 0 writes');
reset role;
select contentpilot_private.cv_add_outcome(:'ws', :'hub', :'sel1', :'ch1', :'story', 'qc_pass', null, :'var1', 101);
select pg_temp.as_user(:'mgr');
select pg_temp.ok((public.cp08_approve(:'b1', 101, :'ch1', :'snap1', :'sha2') ->> 'reason') = 'revision_author_unresolved' and pg_temp.ast(:'b1') = 'pending'
  and (select approver_id is null and revision_author_id is null from public.cp08_approvals where id = :'b1'),
  'D3 human_edit revision: the source records NO author => fail closed (revision_author_unresolved), nothing written, no invented authorization');
-- stale QC: a newer non-pass outcome for the same channel makes the latest outcome != qc_pass
select pg_temp.ok((select count(*) from public.cp08_approvals where variant_id = :'var1' and status = 'approved') = 0, 'D4 no approval is approved at this point');

-- E. bulk (P-3): per-item safe partial semantics ----------------------------------------------------------------------------------------
select pg_temp.as_user(:'owner');
select public.cp08_request_approval(:'varx', 1) ->> 'approval_id' as ax \gset
select channel_id as chx2, snapshot_id as snapx2, content_sha256 as shax from public.cp08_approvals where id = :'ax' \gset
select pg_temp.denied($$select public.cp08_approve_bulk('{}'::jsonb)$$, '22023', 'E1 bulk needs an array');
select pg_temp.denied($$select public.cp08_approve_bulk('[]'::jsonb)$$, '22023', 'E2 bulk needs 1..50 items');
select pg_temp.denied($$select public.cp08_approve_bulk('[{"approval_id":"not-a-uuid"}]'::jsonb)$$, '22023', 'E3 malformed item => generic 22023 (no DB error leaks)');
select pg_temp.denied(format($q$select public.cp08_approve_bulk((select jsonb_agg(jsonb_build_object('approval_id', %L)) from generate_series(1, 51)))$q$, :'ax'), '22023', 'E4 more than 50 items refused');
select public.cp08_approve_bulk(jsonb_build_array(
  jsonb_build_object('approval_id', :'ax', 'revision', 1, 'channel_id', :'chx2', 'snapshot_id', :'snapx2', 'content_sha256', :'shax'),
  jsonb_build_object('approval_id', :'ax', 'revision', 1, 'channel_id', :'chx2', 'snapshot_id', :'snapx2', 'content_sha256', :'shax'),
  jsonb_build_object('approval_id', :'b1', 'revision', 101, 'channel_id', :'ch1', 'snapshot_id', :'snap1', 'content_sha256', :'sha2'),
  jsonb_build_object('approval_id', gen_random_uuid(), 'revision', 1, 'channel_id', :'ch1', 'snapshot_id', :'snap1', 'content_sha256', :'sha1'))) as bulk \gset
select pg_temp.ok((select count(*) from jsonb_array_elements((:'bulk'::jsonb) -> 'items') i where i ->> 'result' = 'approved') = 1
  and (select count(*) from jsonb_array_elements((:'bulk'::jsonb) -> 'items') i where i ->> 'reason' = 'invalid_item') = 1
  and (select count(*) from jsonb_array_elements((:'bulk'::jsonb) -> 'items') i where i ->> 'reason' = 'revision_author_unresolved') = 1
  and (select count(*) from jsonb_array_elements((:'bulk'::jsonb) -> 'items') i where i ->> 'reason' = 'not_allowed') = 1
  and pg_temp.ast(:'ax') = 'approved' and pg_temp.ast(:'b1') = 'pending', 'E5 partial success: one approved, duplicate/unauthorized/unresolved-author items refused with per-item reasons, others untouched');
select pg_temp.as_user(:'viewer');
select public.cp08_approve_bulk(jsonb_build_array(jsonb_build_object('approval_id', :'b1', 'revision', 101, 'channel_id', :'ch1', 'snapshot_id', :'snap1', 'content_sha256', :'sha2'))) as bulk \gset
select pg_temp.ok((:'bulk'::jsonb) -> 'items' -> 0 ->> 'reason' = 'not_allowed' and pg_temp.ast(:'b1') = 'pending', 'E6 a viewer gets per-item not_allowed (no authority from the client list)');

-- F. pq_release ------------------------------------------------------------------------------------------------------------------------------
reset role;
create function pg_temp.nd(e integer) returns uuid security definer language plpgsql as $$
declare v_id uuid;
begin
  insert into public.pq_deliveries (workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
  values (current_setting('c08r.ws')::uuid, current_setting('c08r.hub')::uuid, current_setting('c08r.story')::uuid, current_setting('c08r.ch1')::uuid, 'telegram',
    current_setting('c08r.var1')::uuid, e, 101, current_setting('c08r.snap1')::uuid, current_setting('c08r.asset')::uuid, 'telegram_photo', 1,
    encode(sha256(convert_to(current_setting('c08r.ws') || '|' || current_setting('c08r.hub') || '|' || current_setting('c08r.story') || '|' || current_setting('c08r.ch1') || '|' || e::text, 'UTF8')), 'hex'))
  returning id into v_id;
  return v_id;
end $$;
select pg_temp.nd(9101) as h1, pg_temp.nd(9102) as h2, pg_temp.nd(9103) as h3, pg_temp.nd(9104) as h4, pg_temp.nd(9105) as h5 \gset
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format('select public.pq_release(%L)', :'h1'), '42501', 'F1 a viewer cannot release');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format('select public.pq_release(%L)', :'h1'), '42501', 'F2 the delivery worker cannot release');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format('select public.pq_release(%L)', :'h1'), '42501', 'F3 a stranger cannot release; unknown id = same 42501');
select pg_temp.denied(format('select public.pq_release(%L)', gen_random_uuid()), '42501', 'F3b unknown delivery = 42501');
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.pq_release(%L)', :'h1'), 'CP714', 'F4 the shipped DENY stub is a HARD denial: raise, delivery stays held');
select pg_temp.ok(pg_temp.dst(:'h1') = 'held' and not exists (select 1 from contentpilot_private.pq_audit_log where action = 'pq_release'), 'F4b hard deny wrote nothing');
-- hook doubles (disposable DB only)
select pg_temp.rel($$'allow'$$);
select pg_temp.as_user(:'owner');
select pg_temp.ok((public.pq_release(:'h1') ->> 'result') = 'queued' and pg_temp.dst(:'h1') = 'queued' and (select held_reason is null and attempt_count = 0 from public.pq_deliveries where id = :'h1'),
  'F5 held -> queued only on the exact allow; held_reason cleared; attempt_count untouched');
select pg_temp.ok((select count(*) = 1 from contentpilot_private.pq_audit_log where action = 'pq_release' and (detail ->> 'delivery_id') = :'h1')
  and (select count(*) from public.pq_delivery_attempts) = :n_attempts and (select count(*) from contentpilot_private.pq_leases) = :n_leases
  and (select count(*) from contentpilot_private.cp08_quota_events) = :n_events and not exists (select 1 from public.cp08_approvals where status = 'consumed'),
  'F6 one audit row; no lease / attempt / quota event / consumed approval');
select pg_temp.ok((public.pq_release(:'h1') ->> 'result') = 'not_held', 'F7 a queued delivery is not releasable again (not_held)');
select pg_temp.as_user(:'mgr');
select pg_temp.ok((public.pq_cancel(:'h1') ->> 'result') = 'cancelled' and (public.pq_cancel(:'h2') ->> 'result') = 'cancelled' and (public.pq_release(:'h2') ->> 'result') = 'not_held' and pg_temp.dst(:'h2') = 'cancelled',
  'F8 held release vs cancel (both orders, sequential): cancelled never released; released then cancelled');
-- cap
reset role;
update public.pq_deliveries set attempt_count = max_attempts where id = :'h3';
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.pq_release(%L)', :'h3'), 'CP714', 'F9 attempts_exhausted is HARD even when the hook says allow');
select pg_temp.ok(pg_temp.dst(:'h3') = 'held' and (select count(*) from contentpilot_private.pq_audit_log where action = 'pq_release') = 1, 'F9b exact cap: 0 writes');
update public.pq_deliveries set attempt_count = 0 where id = :'h3' and false;
-- allowlist (DR-6): recoverable deny => refused result, hard deny => raise; always 0 writes
select pg_temp.rel($$'deny:stopped_hub'$$);
select pg_temp.ok((public.pq_release(:'h4') ->> 'result') = 'refused' and (public.pq_release(:'h4') ->> 'reason') = 'stopped_hub' and pg_temp.dst(:'h4') = 'held', 'F10 recoverable deny:stopped_hub => refused, still held');
select pg_temp.rel($$'deny:cp08_off'$$);
select pg_temp.denied(format('select public.pq_release(%L)', :'h4'), 'CP714', 'F11 deny:cp08_off is HARD');
select pg_temp.rel($$'deny:unknown_code'$$);
select pg_temp.denied(format('select public.pq_release(%L)', :'h4'), 'CP714', 'F12 an unclassified code is HARD');
select pg_temp.rel($$null$$);
select pg_temp.denied(format('select public.pq_release(%L)', :'h4'), 'CP714', 'F13 NULL is HARD');
select pg_temp.rel($$'allow '$$);
select pg_temp.denied(format('select public.pq_release(%L)', :'h4'), 'CP714', 'F14 "allow " (not exact) is HARD');
select pg_temp.rel('raise:XX000');
select pg_temp.denied(format('select public.pq_release(%L)', :'h4'), 'XX000', 'F15 an error inside the hook propagates (rolled back)');
select pg_temp.ok(pg_temp.dst(:'h4') = 'held' and (select count(*) from contentpilot_private.pq_audit_log where action = 'pq_release') = 1, 'F16 all hard/recoverable denials left no write');
select pg_temp.rel($$'allow'$$);
select pg_temp.ok((public.pq_release(:'h5') ->> 'result') = 'queued' and (public.pq_cancel(:'h5') ->> 'result') = 'cancelled', 'F17 release then cancel: queued is still cancellable');
select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', false);
select pg_temp.as_user(:'mgr');
select pg_temp.denied(format('select public.pq_release(%L)', pg_temp.nd(9106)), 'CP701', 'F18 CP07 Off blocks release (class N)');
select pg_temp.as_user(:'owner');
select public.set_pq_hub_enabled(:'ws', :'hub', true);
-- restore the EXACT installed release hook definition (captured at the top) + exact check of body and ACL
reset role;
do $$ begin execute current_setting('cp08.rel_def'); end $$;
select pg_temp.ok((select md5(p.prosrc) = :'rel_md5' and p.proacl::text is not distinct from :'rel_acl' from pg_proc p where p.oid = 'contentpilot_private.pq_release_authorization(uuid)'::regprocedure)
  and (select md5(p.prosrc) = :'send_md5' and p.proacl::text is not distinct from :'send_acl' from pg_proc p where p.oid = 'contentpilot_private.pq_send_authorization(uuid)'::regprocedure),
  'F19 both hooks: exact body + ACL identical to the installed ones after the test double is restored');

-- G. supersede revokes stale approvals atomically (same tx), never touches the new binding ---------------------------------------------------
reset role;
select pg_temp.as_user(:'owner');
select public.cp08_request_approval(:'var1', 101) ->> 'approval_id' as p2 \gset
select pg_temp.ok((select status from public.cp08_approvals where id = :'b1') = 'pending' and (select status from public.cp08_approvals where id = :'p2') = 'pending' and :'p2' = :'b1', 'G0 the live request for the active revision is reused');
reset role;
-- an approved approval of the active revision survives a supersede call; after the pointer moves to revision 3 it is revoked by the next supersede
select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var1') ->> 'result' as sres \gset
select pg_temp.ok(pg_temp.ast(:'b1') = 'pending' and pg_temp.ast(:'a4') = 'revoked', 'G1 supersede after the pointer moved to revision 101: the stale pending approval (rev 1) is revoked, the active revision approval survives');
reset role;
select pg_temp.bump(102, true, 'generated');
select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var1') ->> 'result' as sres \gset
select pg_temp.ok(pg_temp.ast(:'b1') = 'revoked' and pg_temp.ast(:'ax') = 'approved', 'G2 supersede after the next revision revokes the stale approval of THIS variant only (other variant untouched)');
select pg_temp.ok((select count(*) from contentpilot_private.cp08_audit_log where action = 'approval_decided' and detail = '{"to_state":"revoked","kind":"revoked","mode":"semi","count":1}') >= 2,
  'G3 each stale revoke is audited with the exact count');
select pg_temp.as_user(:'owner');
select (select content_sha256 from public.cv_variant_revisions where variant_id = :'var1' and revision = 102) as sha3 \gset
select public.cp08_request_approval(:'var1', 102) ->> 'approval_id' as c3 \gset
select pg_temp.ok((public.cp08_approve(:'c3', 102, :'ch1', :'snap1', :'sha3') ->> 'result') = 'approved', 'G4 a generated revision 3 with fresh qc_pass is approvable (fresh QC + fresh approval for every new revision)');
select pg_temp.ok(not exists (select 1 from public.cp08_approvals where variant_id = :'var1' and revision = 102 and status = 'approved' and approver_id is null), 'G5 approved rows always carry approver and author');
-- retarget/hash drift: a stale binding of an approved approval is revoked by supersede (simulated by moving the pointer back to an older revision)
reset role;
update public.cv_variants set active_revision = 1, pointer_seq = pointer_seq + 1 where id = :'var1';
select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var1') ->> 'result' as sres \gset
select pg_temp.ok(pg_temp.ast(:'c3') = 'revoked', 'G6 an APPROVED approval of a revision that is no longer active is revoked by supersede');
select pg_temp.denied(format($q$update public.cp08_approvals set status = 'approved' where id = %L$q$, :'c3'), '23514', 'G7 revoked approval can never be resurrected');
reset role;
alter table public.cv_variants enable trigger cv_variants_cp08_revoke_stale;

-- H2. same-transaction revoke on the pointer writer itself (trigger on cv_variants.active_revision) --------------------------------------------
select pg_temp.ok((select tgenabled = 'O' from pg_trigger where tgrelid = 'public.cv_variants'::regclass and tgname = 'cv_variants_cp08_revoke_stale'), 'H2-0 pointer trigger installed and enabled');
select pg_temp.as_user(:'owner');
select public.cp08_request_approval(:'var1', 1) ->> 'approval_id' as h1 \gset
reset role;
select c3_status from (select status as c3_status from public.cp08_approvals where id = :'c3') x \gset
select decided_at as c3_dec from public.cp08_approvals where id = :'c3' \gset
select (select active_revision from public.cv_variants where id = :'var1') as ar0 \gset
select pg_temp.bump(103, false, 'human_edit'); -- the pointer write itself, no supersede call
select pg_temp.ok(pg_temp.ast(:'h1') = 'revoked' and (select decided_at is not null from public.cp08_approvals where id = :'h1'), 'H2-1 a PENDING approval of the previous revision is revoked by the pointer write itself (no supersede needed)');
select pg_temp.ok((select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked' and detail->>'approval_id' = :'h1') = 1
  and (select count(*) from contentpilot_private.cp08_audit_log where action = 'approval_decided' and detail->>'to_state' = 'revoked' and workspace_id = (select workspace_id from public.cp08_approvals where id = :'h1')) >= 1
  and not exists (select 1 from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked' and detail::text ~* 'rendered_text|c08 phase2 text'),
  'H2-2 exactly one per-row audit with the exact binding ids and no content');
select pg_temp.ok(pg_temp.ast(:'c3') = :'c3_status' and (select decided_at is not distinct from :'c3_dec'::timestamptz from public.cp08_approvals where id = :'c3'), 'H2-3 terminal rows are untouched');
select pg_temp.as_user(:'owner');
select public.cp08_request_approval(:'var1', 103) ->> 'approval_id' as h2 \gset
reset role;
-- an APPROVED stale row (forced to the approved shape the RPC writes): the pointer write revokes it too
update public.cp08_approvals set status = 'approved', approver_id = :'owner'::uuid, revision_author_id = :'owner'::uuid, self_approved = true, decided_at = now() where id = :'h2';
select count(*) as n_aud0 from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked' \gset
-- no-op through the real writer (same revision, same seq) must not fire; an illegal seq bump on an unchanged pointer stays refused by the (unrelaxed) guard
select pointer_seq as seq0 from public.cv_variants where id = :'var1' \gset
select contentpilot_private.cv_set_active_revision(:'var1', :'seq0', 103) as seq1 \gset
select pg_temp.ok(:'seq1'::bigint = :'seq0'::bigint and pg_temp.ast(:'h2') = 'approved' and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked') = :n_aud0, 'H2-4 a no-op pointer write (real helper) does not revoke or audit');
select pg_temp.denied(format($q$update public.cv_variants set active_revision = 103, pointer_seq = pointer_seq + 1 where id = %L$q$, :'var1'), '42501', 'H2-4b guard still rejects a seq bump without a pointer change');
-- rollback of the writer transaction restores pointer, approval and audit together
savepoint h2sp;
select pg_temp.bump(104, false, 'human_edit');
select pg_temp.ok(pg_temp.ast(:'h2') = 'revoked', 'H2-5a an APPROVED approval of the previous revision is revoked by the pointer write');
rollback to savepoint h2sp;
select pg_temp.ok(pg_temp.ast(:'h2') = 'approved' and (select active_revision from public.cv_variants where id = :'var1') = 103
  and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked') = :n_aud0, 'H2-5b rollback restores pointer, approval status and audit together');
select pg_temp.bump(104, false, 'human_edit');
select pg_temp.as_user(:'dw');
select public.pq_supersede_revision(:'var1') ->> 'result' as sres \gset
select pg_temp.ok(pg_temp.ast(:'h2') = 'revoked' and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked' and detail->>'approval_id' = :'h2') = 1, 'H2-6 a later worker supersede adds no duplicate audit for the already revoked row');
reset role;
select pg_temp.ok(pg_temp.ast(:'ax') = 'approved', 'H2-7 the other variant is untouched');
select pg_temp.ok((select count(*) from public.pq_delivery_attempts) = :n_attempts and (select count(*) from contentpilot_private.cp08_quota_events) = :n_events and not exists (select 1 from public.cp08_approvals where status = 'consumed'),
  'H1 no phase-2 path consumed an approval, wrote a quota event or created an attempt');
-- E1. OD-2 / P-7 prerequisite: trusted human-edit authorship (cp08_submit_human_edit) -----------------------------------------------------------
-- The submit RPC writes the revision + author + a `candidate` outcome ONLY. The engine steps that do not exist for an edit yet (QC on the exact hash, asset binding,
-- differentiation round, activate) are STAND-INS below, written by the disposable-DB superuser through the real internal writers (cv_add_outcome / cv_set_active_revision);
-- they are labelled e1_stand_in and are NOT claimed as the production QC path (open gap: engine-only QC recorder for human_edit revisions).
reset role;
\set segA '[{"field":"body","text":"E1 human edit A","break_after":false,"intent":"assert","claim_ids":[]}]'
\set segB '[{"field":"body","text":"E1 human edit B","break_after":false,"intent":"assert","claim_ids":[]}]'
\set segBad '[{"field":"body","text":"E1 bad","break_after":false,"intent":"assert","claim_ids":["f_ffffffffffffffff"]}]'
select active_revision as e1base, pointer_seq as e1seq from public.cv_variants where id = :'var1' \gset
select count(*) as n_auth0 from public.cp08_revision_authors \gset
select pg_temp.as_user(:'viewer');
select pg_temp.denied(format($q$select public.cp08_submit_human_edit(%L, %s, %s, %L::jsonb)$q$, :'var1', :e1base, :e1seq, :'segA'), '42501', 'E1-1a viewer cannot submit a human edit');
select pg_temp.as_user(:'stranger');
select pg_temp.denied(format($q$select public.cp08_submit_human_edit(%L, %s, %s, %L::jsonb)$q$, :'var1', :e1base, :e1seq, :'segA'), '42501', 'E1-1b foreign user cannot submit a human edit');
select pg_temp.as_user(:'dw');
select pg_temp.denied(format($q$select public.cp08_submit_human_edit(%L, %s, %s, %L::jsonb)$q$, :'var1', :e1base, :e1seq, :'segA'), '42501', 'E1-1c delivery worker cannot submit a human edit');
select pg_temp.as_user(:'mgr');
select pg_temp.ok((public.cp08_submit_human_edit(:'var1', :e1base, :e1seq + 1, :'segA'::jsonb) ->> 'reason') = 'stale_base'
  and (public.cp08_submit_human_edit(:'var1', :e1base + 1, :e1seq, :'segA'::jsonb) ->> 'reason') = 'stale_base', 'E1-2 stale pointer_seq / base revision => stale_base');
select pg_temp.ok((public.cp08_submit_human_edit(:'var1', :e1base, :e1seq, :'segBad'::jsonb) ->> 'reason') = 'invalid_edit'
  and (public.cp08_submit_human_edit(:'var1', :e1base, :e1seq, '[]'::jsonb) ->> 'reason') = 'invalid_edit', 'E1-3 unpinned claim / empty segments => invalid_edit');
select pg_temp.ok((select count(*) from public.cp08_revision_authors) = :n_auth0, 'E1-3b refusals wrote nothing');
select public.cp08_submit_human_edit(:'var1', :e1base, :e1seq, :'segA'::jsonb) ->> 'revision' as e1rev \gset
select pg_temp.ok((select (kind, qc_code_version) = ('human_edit', (select s.qc_code_version from public.cv_selections s where s.id = :'sel1')) from public.cv_variant_revisions where variant_id = :'var1' and revision = :e1rev)
  and (select (author_id, source) = (:'mgr'::uuid, 'human_edit') from public.cp08_revision_authors where variant_id = :'var1' and revision = :e1rev)
  and (select active_revision = :e1base and pointer_seq = :e1seq from public.cv_variants where id = :'var1')
  and (select (outcome, revision) = ('candidate', :e1rev) from public.cv_channel_outcomes where selection_id = :'sel1' and channel_id = :'ch1' order by seq desc limit 1)
  and not exists (select 1 from public.cv_variant_qc_results where variant_id = :'var1' and revision = :e1rev)
  and not exists (select 1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = :e1rev)
  and exists (select 1 from contentpilot_private.pq_audit_log where action = 'cp08_human_edit_submitted' and actor_id = :'mgr'::uuid and (detail ->> 'revision')::int = :e1rev and detail ->> 'author_id' = :'mgr'),
  'E1-4 submit: human_edit revision + author = auth.uid() + candidate outcome only; NO QC rows, NO binding, pointer unmoved; audit actor exact');
-- the write RPC runs in its own statement (\gset); the checks read afterwards (no volatile write + read in one SELECT)
select r ->> 'result' as e1b_result, r ->> 'revision' as e1rev_b, r ->> 'content_sha256' as e1sha_b from (select public.cp08_submit_human_edit(:'var1', :e1base, :e1seq, :'segB'::jsonb) as r) q \gset
select pg_temp.ok(:'e1b_result' = 'submitted' and :'e1rev_b'::int <> :e1rev
  and (select author_id = :'mgr'::uuid from public.cp08_revision_authors where variant_id = :'var1' and revision = :'e1rev_b'::int)
  and (select content_sha256 = :'e1sha_b' from public.cv_variant_revisions where variant_id = :'var1' and revision = :'e1rev_b'::int)
  and (select count(*) from public.cp08_revision_authors where variant_id = :'var1' and revision in (:e1rev, :'e1rev_b'::int)) = 2,
  'E1-4b a second edit on the same base is a separate, distinct revision with its own author row and exact hash');
set role authenticated;
select pg_temp.denied(format($q$insert into public.cp08_revision_authors (workspace_id, hub_id, variant_id, revision, author_id) values (%L, %L, %L, %s, %L)$q$, :'ws', :'hub', :'var1', :e1rev, :'viewer'), '42501', 'E1-5 no API DML: author rows cannot be forged by the caller (RLS/ACL)');
reset role;
do $$ begin
  update public.cp08_revision_authors set author_id = '00000000-0000-0000-0000-0000000c7a03';
  raise sqlstate 'CPE01' using message = 'ASSERTION FAILED: E1-6 authorship is mutable';
exception when sqlstate 'CPE01' then raise; when sqlstate '42501' then raise notice 'ok - E1-6 authorship rows are immutable (refuse_change 42501)'; end $$;
-- stand-in for the engine steps (see header): bind the same image, make the edit active, QC optional
create function pg_temp.e1_stand_in(n integer, qc boolean) returns void language plpgsql as $$
declare vr uuid := current_setting('c08r.var1')::uuid; ws uuid := current_setting('c08r.ws')::uuid; hb uuid := current_setting('c08r.hub')::uuid; r public.cv_variant_revisions;
begin
  select * into r from public.cv_variant_revisions where variant_id = vr and revision = n;
  insert into public.cv_variant_asset_bindings (workspace_id, hub_id, variant_id, revision, selection_id, story_id, asset_id, spec_key)
    select ws, hb, vr, n, b.selection_id, b.story_id, b.asset_id, b.spec_key from public.cv_variant_asset_bindings b where b.variant_id = vr and b.revision = 1 on conflict do nothing;
  if qc then perform contentpilot_private.cv_add_outcome(ws, hb, r.selection_id, r.channel_id, r.story_id, 'qc_pass', null, vr, n); end if;
end $$;
select pg_temp.e1_stand_in(:e1rev, false);
select contentpilot_private.cv_set_active_revision(:'var1', :e1seq, :e1rev) as e1seq2 \gset
select content_sha256 as e1sha, snapshot_id as e1snap from public.cv_variant_revisions where variant_id = :'var1' and revision = :e1rev \gset
select pg_temp.as_user(:'mgr');
select public.cp08_request_approval(:'var1', :e1rev) ->> 'approval_id' as e1a \gset
select pg_temp.as_user(:'owner');
select pg_temp.ok((public.cp08_approve(:'e1a', :e1rev, :'ch1', :'e1snap', :'e1sha') ->> 'reason') = 'qc_required' and pg_temp.ast(:'e1a') = 'pending', 'E1-7 human edit WITHOUT independent QC cannot be approved (qc_required), author known or not');
reset role;
-- E1-12 lock-order / serialization contract of the submit writer (static proof; a multi-session submit race needs a COMMITTED CP06 chain and is not part of this suite):
-- the per-selection advisory lock is taken BEFORE the variant row lock, and the variant lock is exclusive (FOR UPDATE, as in generation/QC writers) so two submits from
-- different selections of the same variant serialize on it and max(revision)+1 cannot collide.
select pg_temp.ok(pg_get_functiondef('public.cp08_submit_human_edit(uuid,integer,bigint,jsonb,jsonb)'::regprocedure) ~ 'pg_advisory_xact_lock[\s\S]*from public\.cv_variants x where x\.id = p_variant_id for update'
  and pg_get_functiondef('public.cp08_submit_human_edit(uuid,integer,bigint,jsonb,jsonb)'::regprocedure) !~ 'cv_variants x where x\.id = p_variant_id for share',
  'E1-12 submit: selection advisory first, then exclusive variant row lock (no SHARE)');
-- E1-13 recorder lock order = actual CP06 order (HUB setting SHARE, then selection advisory, then variant); advisory-before-SHARE deadlocks with a queued exclusive setting writer.
-- Dynamic proof: tests/db/concurrency/cp08_phase2_approvals.sh section 4.
select pg_temp.ok(pg_get_functiondef('public.cp08_record_edit_qc(uuid,uuid,uuid,integer,text,jsonb)'::regprocedure) ~ 'cp06_hub_settings[\s\S]*for share;[\s\S]*pg_advisory_xact_lock[\s\S]*from public\.cv_variants v where v\.id = p_variant_id for update',
  'E1-13 recorder: HUB setting SHARE, then selection advisory, then variant row lock');
-- E1-8/E1-10 positive stand-ins were removed: the positive P-7 chain runs through the real engine RPCs in section P7 below (E1-7 above stays a negative-only check).
reset role;
-- legacy human_edit revisions (earlier fixtures, no author row) still fail closed
select pg_temp.ok(exists (select 1 from public.cv_variant_revisions r where r.kind = 'human_edit' and not exists (select 1 from public.cp08_revision_authors x where (x.variant_id, x.revision) = (r.variant_id, r.revision))),
  'E1-11 legacy human_edit revisions without provenance exist in this fixture and keep revision_author_unresolved (covered by D3 above)');
-- E2. Engine-only QC recorder for a human edit (cp08_record_edit_qc). Real RPCs with deterministic QC input; qc_pass/binding/differentiation/activate remain the existing engine steps (gap, not claimed).
reset role;
select pg_temp.as_user(:'owner');
select pointer_seq as e2seq, active_revision as e2base from public.cv_variants where id = :'var1' \gset
-- the active revision is E1's segA (E1-7 stand-in), so E2 must submit DIFFERENT text (identical text => no_change => null revision/hash)
\set segE2 '[{"field":"body","text":"E2 human edit","break_after":false,"intent":"assert","claim_ids":[]}]'
select coalesce(r ->> 'result', '-') as e2sub, coalesce(r ->> 'reason', '-') as e2subr, coalesce(r ->> 'revision', '') as e2rev, coalesce(r ->> 'content_sha256', '') as e2sha from (select public.cp08_submit_human_edit(:'var1', :e2base, :e2seq, :'segE2'::jsonb) as r) q \gset
select pg_temp.ok(:'e2sub' = 'submitted' and (:'e2rev') <> '' and (:'e2sha') <> '', format('E2-0 distinct edit submitted before using its revision/hash (result=%s reason=%s)', :'e2sub', :'e2subr'));
reset role;
select jsonb_build_object('outcome', 'qc_text_pass', 'results', (select jsonb_agg(jsonb_build_object('rule_id', x.rule_id, 'result', 'pass')) from contentpilot_private.cv_qc_rules x
  where x.qc_code_version = (select s.qc_code_version from public.cv_selections s where s.id = :'sel1') and x.mandatory))::text as e2qc \gset
select jsonb_build_object('outcome', 'qc_text_pass', 'results', '[]'::jsonb)::text as e2qc_empty \gset
select count(*) as e2_mand from contentpilot_private.cv_qc_rules x where x.qc_code_version = (select s.qc_code_version from public.cv_selections s where s.id = :'sel1') and x.mandatory \gset
select r.workspace_id as e2lw, r.hub_id as e2lh, r.variant_id as e2lv, r.revision as e2lr, r.content_sha256 as e2ls from public.cv_variant_revisions r
  where r.kind = 'human_edit' and not exists (select 1 from public.cp08_revision_authors x where (x.variant_id, x.revision) = (r.variant_id, r.revision)) limit 1 \gset
select pg_temp.as_user(:'owner');
set role authenticated;
select pg_temp.denied(format($q$select public.cp08_record_edit_qc(%L, %L, %L, %s, %L, %L::jsonb)$q$, :'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc'), '42501', 'E2-1 an Owner/manager cannot record a QC verdict (ACL: engine role only)');
reset role;
set role contentpilot_cp06_engine;
select pg_temp.denied(format($q$select public.cp08_record_edit_qc(%L, %L, %L, %s, %L, %L::jsonb)$q$, :'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc'), '22023', 'E2-2 a session carrying a user identity (dual role) is refused even as the engine role');
select pg_temp.as_user('');
select pg_temp.ok((public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, repeat('0', 64), :'e2qc'::jsonb) ->> 'reason') = 'hash_mismatch', 'E2-3a wrong content hash refused');
select pg_temp.ok((public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc_empty'::jsonb) ->> 'reason') = 'invalid_qc'
  and (public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', replace(:'e2qc', '"pass"', '"fail"')::jsonb) ->> 'reason') = 'invalid_qc', 'E2-3b incomplete coverage / verdict inconsistent with its own rows refused (no raw verdict shortcut)');
select pg_temp.ok((public.cp08_record_edit_qc(:'e2lw', :'e2lh', :'e2lv', :e2lr, :'e2ls', :'e2qc'::jsonb) ->> 'reason') = 'not_human_edit', 'E2-3c legacy human_edit without provenance refused');
select pg_temp.ok((public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e1rev, :'e1sha', :'e2qc'::jsonb) ->> 'reason') = 'stale_edit', 'E2-3d an edit that is no longer the latest revision is refused (stale)');
reset role;
select pg_temp.ok(not exists (select 1 from public.cv_variant_qc_results where variant_id = :'var1' and revision = :e2rev), 'E2-3e every refusal wrote no QC row');
-- CP06 OFF refusal (the HUB setting is restored by the final rollback)
select pg_temp.as_user(:'owner');
set role authenticated;
select public.set_cp06_hub_enabled(:'ws', :'hub', false);
reset role;
select pg_temp.as_user('');
set role contentpilot_cp06_engine;
select pg_temp.ok((public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc'::jsonb) ->> 'reason') = 'hub_off', 'E2-4 CP06 OFF refuses the recorder');
reset role;
select pg_temp.as_user(:'owner');
set role authenticated;
select public.set_cp06_hub_enabled(:'ws', :'hub', true);
reset role;
select pg_temp.as_user('');
set role contentpilot_cp06_engine;
select r ->> 'result' as e2res, r ->> 'outcome' as e2out from (select public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc'::jsonb) as r) q \gset
select r ->> 'replayed' as e2rep from (select public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc'::jsonb) as r) q \gset
reset role;
select pg_temp.ok(:'e2res' = 'recorded' and :'e2out' = 'qc_text_pass' and :'e2rep' = 'true'
  and (select (outcome, revision) = ('qc_text_pass', :e2rev) from public.cv_channel_outcomes where selection_id = :'sel1' and channel_id = :'ch1' order by seq desc limit 1)
  and (select count(*) from public.cv_variant_qc_results where variant_id = :'var1' and revision = :e2rev) = :e2_mand
  and (select count(*) from public.cv_channel_outcomes where variant_id = :'var1' and revision = :e2rev and outcome = 'qc_text_pass') = 1
  and not exists (select 1 from public.cv_channel_outcomes where variant_id = :'var1' and revision = :e2rev and outcome = 'qc_pass')
  and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_edit_qc_recorded' and detail ->> 'content_sha256' = :'e2sha' and (detail ->> 'revision')::int = :e2rev) = 1,
  'E2-5 validated engine QC on the exact hash: qc_text_pass + one row per mandatory rule + one audit; exact replay writes nothing; NOT qc_pass (binding/differentiation/activate remain separate)');
-- E3: a settled revision never reports a changed / malformed / duplicated payload as an exact replay (refused, zero writes)
select pg_temp.as_user('');
set role contentpilot_cp06_engine;
select public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', jsonb_set(:'e2qc'::jsonb, '{results,0,detail}', '"changed"'))  ->> 'reason' as e3_detail,
       public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', :'e2qc_empty'::jsonb) ->> 'reason' as e3_empty,
       public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', jsonb_set(:'e2qc'::jsonb, '{outcome}', '"qc_fail"')) ->> 'reason' as e3_outcome,
       public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :e2rev, :'e2sha', jsonb_set(:'e2qc'::jsonb, '{results}', (:'e2qc'::jsonb -> 'results') || (:'e2qc'::jsonb -> 'results' -> 0))) ->> 'reason' as e3_dup \gset
reset role;
select pg_temp.ok(:'e3_detail' in ('replay_conflict', 'invalid_qc') and :'e3_empty' = 'invalid_qc' and :'e3_outcome' in ('replay_conflict', 'invalid_qc') and :'e3_dup' in ('replay_conflict', 'invalid_qc')
  and (select count(*) from public.cv_variant_qc_results where variant_id = :'var1' and revision = :e2rev) = :e2_mand
  and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_edit_qc_recorded' and detail ->> 'content_sha256' = :'e2sha') = 1,
  format('E3-1 conflicting/malformed/duplicated replay refused with zero writes (detail=%s empty=%s outcome=%s dup=%s)', :'e3_detail', :'e3_empty', :'e3_outcome', :'e3_dup'));
-- P7. REAL chain (§5.2/§7, P-7): submit -> cp08_record_edit_qc -> bind_variant_asset -> record_differentiation_round -> activate_variant_revision -> request -> cp08_approve.
-- No direct DML on outcomes/QC/bindings/pointer in the positive path. Runtime caller of the engine steps for an edit is NOT built yet (open gap, see HANDOFF).
reset role;
\set p7seg1 '[{"field":"body","text":"P7 manager edit","break_after":false,"intent":"assert","claim_ids":[]}]'
\set p7seg2 '[{"field":"body","text":"P7 owner edit","break_after":false,"intent":"assert","claim_ids":[]}]'
-- chain 1: manager edits, Owner approves => self_approved=false; e1a (pending on the previous pointer) is revoked atomically by the pointer advance
\set p7who :mgr
\set p7seg :p7seg1
\set p7approver :owner
\set p7self false
\set p7tag mgr-edit
\ir lib/cp08_p7_chain.sql
select pg_temp.ok(pg_temp.ast(:'e1a') = 'revoked' and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked' and detail ->> 'approval_id' = :'e1a') = 1,
  'P7-8 the stale pending approval (E1-7) was revoked by the real activate (one audit)');
select :'p7a' as p7a1, :p7rev as p7rev1 \gset
-- chain 2: Owner edits the active edit and approves it themself => self_approved=true (OD-2); the approved row of chain 1 is revoked atomically
\set p7who :owner
\set p7seg :p7seg2
\set p7tag owner-edit
\set p7self true
\ir lib/cp08_p7_chain.sql
select pg_temp.ok(pg_temp.ast(:'p7a1') = 'revoked' and (select count(*) from contentpilot_private.pq_audit_log where action = 'cp08_approval_revoked' and detail ->> 'approval_id' = :'p7a1') = 1
  and pg_temp.ast(:'p7a') = 'approved' and :'p7a' <> :'p7a1',
  'P7-9 the approved row of the previous edit was revoked atomically by the pointer advance; the new edit has its own approved row');
select pg_temp.ok(:'p7ap' = 'approved' and :p7rev::int <> :p7rev1::int and (select count(*) from public.cp08_approvals where variant_id = :'var1' and status = 'approved') = 1,
  'P7-10 exactly one live approval remains and it is bound to the newest edit');
rollback;
