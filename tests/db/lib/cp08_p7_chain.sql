-- CP08 P-7 chain (design §5.2/§7): REAL RPCs only, no direct DML on outcomes / QC rows / bindings / pointer.
-- Inputs (psql vars): p7who (editor uuid), p7seg (segments json), p7approver (uuid), p7self ('true'|'false'), p7tag (label).
-- Needs the 99zd session: pg_temp.ok/denied/as_user/ast, vars ws hub var1 ch1 sel1 asset1 e2qc (valid mandatory-rule QC payload).
-- Every write RPC runs in its own \gset statement; assertions read afterwards (no volatile write + read in one SELECT).
reset role;
select pg_temp.as_user(:'p7who');
select pointer_seq as p7seq0, active_revision as p7base from public.cv_variants where id = :'var1' \gset
select coalesce(r ->> 'result', '-') as p7sub, coalesce(r ->> 'reason', '-') as p7subr, coalesce(r ->> 'revision', '') as p7rev, coalesce(r ->> 'content_sha256', '') as p7sha from (select public.cp08_submit_human_edit(:'var1', :p7base, :p7seq0, :'p7seg'::jsonb) as r) q \gset
-- assert the RPC result BEFORE any nullable var is interpolated unquoted
select pg_temp.ok(:'p7sub' = 'submitted' and (:'p7rev') <> '' and (:'p7sha') <> '', format('P7[%s]-0 submit returned a revision/hash (result=%s reason=%s)', :'p7tag', :'p7sub', :'p7subr'));
select snapshot_id as p7snap from public.cv_variant_revisions where variant_id = :'var1' and revision = :p7rev \gset
select pg_temp.ok(:'p7sub' = 'submitted' and (select author_id = :'p7who'::uuid from public.cp08_revision_authors where variant_id = :'var1' and revision = :p7rev),
  format('P7[%s]-1 submit: edit revision %s authored by the server-derived auth.uid', :'p7tag', :'p7rev'));
-- before QC: the edit cannot be activated and no approval can be requested for it
select pg_temp.denied(format('select public.activate_variant_revision(%L, %L, %L, %s, %s)', :'ws', :'hub', :'var1', :p7rev, :p7seq0), 'CP619', format('P7[%s]-2a activation before QC refused (not qc_pass)', :'p7tag'));
select pg_temp.ok((public.cp08_request_approval(:'var1', :p7rev::int) ->> 'reason') = 'revision_not_active', format('P7[%s]-2b no approval can be requested for a not-yet-active edit', :'p7tag'));
-- independent engine QC on the exact hash
reset role;
set role contentpilot_cp06_engine;
select pg_temp.as_user('');
select r ->> 'result' as p7qc, r ->> 'outcome' as p7qco from (select public.cp08_record_edit_qc(:'ws', :'hub', :'var1', :p7rev, :'p7sha', :'e2qc'::jsonb) as r) q \gset
select public.bind_variant_asset(:'ws', :'hub', :'var1', :p7rev, :'asset1', 'telegram_photo');
reset role;
select pg_temp.ok(:'p7qc' = 'recorded' and :'p7qco' = 'qc_text_pass'
  and exists (select 1 from public.cv_variant_asset_bindings where variant_id = :'var1' and revision = :p7rev and asset_id = :'asset1')
  and (select active_revision = :p7base and pointer_seq = :p7seq0 from public.cv_variants where id = :'var1'),
  format('P7[%s]-3 engine QC (qc_text_pass) + engine asset binding; pointer still unmoved', :'p7tag'));
select pg_temp.as_user(:'p7who');
select pg_temp.denied(format('select public.activate_variant_revision(%L, %L, %L, %s, %s)', :'ws', :'hub', :'var1', :p7rev, :p7seq0), 'CP619', format('P7[%s]-4 activation without a differentiation pass refused', :'p7tag'));
-- differentiation round over the exact current set (all pass), engine role
reset role;
select contentpilot_private.cv_diff_set_hash(:'sel1') as p7hash \gset
select coalesce(jsonb_agg(jsonb_build_object('channel_id', channel_id, 'result', 'pass')), '[]'::jsonb)::text as p7verd from contentpilot_private.cv_diff_set(:'sel1') \gset
select coalesce(max(round), 0) + 1 as p7round from public.cv_differentiation_rounds where selection_id = :'sel1' \gset
select pg_temp.ok(exists (select 1 from contentpilot_private.cv_diff_set(:'sel1') d where d.channel_id = :'ch1' and d.variant_id = :'var1' and d.revision = :p7rev), format('P7[%s]-5a the edit is the channel entry of the differentiation set', :'p7tag'));
set role contentpilot_cp06_engine;
select pg_temp.as_user('');
select r ->> 'result' as p7dr from (select public.record_differentiation_round(:'ws', :'hub', :'sel1', :p7round, :'p7hash', :'p7verd'::jsonb) as r) q \gset
reset role;
select pg_temp.ok(:'p7dr' = 'recorded'
  and (select (outcome, revision) = ('qc_pass', :p7rev) from public.cv_channel_outcomes where selection_id = :'sel1' and channel_id = :'ch1' order by seq desc limit 1)
  and exists (select 1 from public.cv_differentiation_verdicts where selection_id = :'sel1' and round = :p7round and channel_id = :'ch1' and variant_id = :'var1' and revision = :p7rev and result = 'pass'),
  format('P7[%s]-5 differentiation round %s recorded by the engine => qc_pass on the exact edit revision', :'p7tag', :'p7round'));
-- stale approval on the previous pointer (live row, if any) must be revoked in the same transaction as the pointer advance
select count(*) as p7old_n from public.cp08_approvals where variant_id = :'var1' and status in ('pending', 'approved') \gset
select pg_temp.as_user(:'p7who');
select public.activate_variant_revision(:'ws', :'hub', :'var1', :p7rev, :p7seq0) as p7seq1 \gset
reset role;
select pg_temp.ok((select (active_revision, pointer_seq) = (:p7rev, :p7seq1) from public.cv_variants where id = :'var1')
  and not exists (select 1 from public.cp08_approvals where variant_id = :'var1' and status in ('pending', 'approved') and revision <> :p7rev),
  format('P7[%s]-6 activate (manager RPC) moved the pointer to the edit; no live approval remains on an older revision (D2 same-tx revoke); old live rows=%s', :'p7tag', :'p7old_n'));
-- approval of the exact edit revision
select pg_temp.as_user(:'p7approver');
select coalesce(r ->> 'approval_id', '') as p7a, coalesce(r ->> 'result', '-') as p7req from (select public.cp08_request_approval(:'var1', :p7rev::int) as r) q \gset
select pg_temp.ok(:'p7a' <> '', format('P7[%s]-6b approval requested for the active edit (result=%s)', :'p7tag', :'p7req'));
select r ->> 'result' as p7ap, coalesce(r ->> 'reason', '-') as p7apr from (select public.cp08_approve(:'p7a', :p7rev::int, :'ch1', :'p7snap', :'p7sha') as r) q \gset
reset role;
select pg_temp.ok(:'p7ap' = 'approved'
  and (select (approver_id, revision_author_id, self_approved, revision, content_sha256) = (:'p7approver'::uuid, :'p7who'::uuid, :'p7self'::boolean, :p7rev, :'p7sha') from public.cp08_approvals where id = :'p7a')
  and exists (select 1 from contentpilot_private.pq_audit_log where action = 'cp08_approval_approved' and actor_id = :'p7approver'::uuid and detail ->> 'approval_id' = :'p7a'
    and detail ->> 'revision_author_id' = :'p7who' and detail ->> 'self_approved' = :'p7self'),
  format('P7[%s]-7 approve after real engine QC: author=%s approver=%s self_approved=%s (server-derived), audit actor exact (result=%s reason=%s)', :'p7tag', :'p7who', :'p7approver', :'p7self', :'p7ap', :'p7apr'));
