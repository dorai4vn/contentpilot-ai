#!/usr/bin/env bash
# CP08 phase 1 (schema/RLS/route guard) rollback regression (DISPOSABLE databases only). Own scratch database, never the main test database.
#   0. everything older than the phase-1 migration (incl. CP07 + phase 0, with the legacy before_* hooks) -> fingerprint F0; phase-0 boundary: NO CP08 object exists
#   1. apply phase 1, run its down script -> catalog fingerprint (columns, ACLs, RLS, policies, functions, triggers, constraints, indexes) == F0; pre-existing data identical
#   2. apply/down/apply: the second apply is identical to the first
#   3. down REFUSES while any CP08 state exists (nothing dropped, data untouched), and succeeds once it is gone
set -euo pipefail
: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
P1="20261217090000_cp08_phase1_schema"
SCRATCH="cp08p1_rollback_scratch"
SCRATCH_URL="$(printf '%s' "$TEST_DATABASE_URL" | sed -E "s#^(postgres(ql)?://[^/?]*/)[^?]*#\1$SCRATCH#")"
if [[ "$SCRATCH_URL" == "$TEST_DATABASE_URL" ]]; then echo "Cannot derive a scratch database URL; refusing to run" >&2; exit 1; fi
ADMIN=(psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1)
PSQL=(psql "$SCRATCH_URL" -X -q -v ON_ERROR_STOP=1)
cleanup() { "${ADMIN[@]}" -c "drop database if exists $SCRATCH with (force)" >/dev/null 2>&1 || true; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"; cleanup' EXIT
echo "  creating scratch database $SCRATCH"
"${ADMIN[@]}" -c "drop database if exists $SCRATCH with (force)"
"${ADMIN[@]}" -c "create database $SCRATCH encoding 'UTF8' template template0 lc_collate 'C.UTF-8' lc_ctype 'C.UTF-8'" 2>/dev/null \
  || "${ADMIN[@]}" -c "create database $SCRATCH template template0 encoding 'UTF8'"
"${PSQL[@]}" -c "drop schema if exists public cascade; create schema public;"
"${PSQL[@]}" -f "$TESTS/00_supabase_shim.sql"
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f")"
  [[ "${base%%_*}" < "${P1%%_*}" ]] || continue
  hook="$TESTS/hooks/before_$base"
  if [[ -f "$hook" ]]; then "${PSQL[@]}" -o /dev/null -f "$hook" >/dev/null 2>&1; fi
  "${PSQL[@]}" -f "$f"
done
# A migration newer than phase 1 cannot silently skip this test: it must be listed here explicitly when it exists.
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f" .sql)"
  [[ "$base" == "20261218090000_cp08_phase2_approvals_release" || "$base" == "20261219090000_cp08_phase3_stop_config_quota" || "$base" == "20261220090000_cp08_phase4_send_authorization" || "$base" == "20261221090000_cp08_phase5_precall_check" ]] && continue # owned by cp08_phase2/3/4_rollback.sh (exact names only)
  [[ "$base" == "20261222090000_cp08_read_effective_state" ]] && continue # owned by cp08_phase71_rollback.sh (exact name only)
  [[ "$base" == "20261223090000_cp08_list_channel_page" ]] && continue # owned by cp08_phase71c_rollback.sh (exact name only)
  [[ "$base" == "20261226110000_mc_p2b_windows_claims" ]] && continue # owned by mc_p2b_rollback.sh (exact name only)
  [[ "$base" == "20261226120000_mc_p3d_equal_channels" ]] && continue # owned by mc_p3d_rollback.sh (exact name only)
  [[ "$base" == "20261226130000_mc_p4b_facebook_review_gate" ]] && continue # owned by mc_p4b_rollback.sh (exact name only)
  [[ "$base" == "20261226140000_mc_p4c_facebook_review_toggle" ]] && continue # owned by mc_p4c_rollback.sh (exact name only)
  [[ "$base" == "20261227090000_fb1_facebook_connect_sessions" ]] && continue # owned by fb1_rollback.sh (exact name only)
  [[ "$base" == "20261228090000_fb3_facebook_publish_permission_gate" ]] && continue # owned by fb3_rollback.sh (exact name only)
  [[ "$base" == "20261229090000_fb4_facebook_publish_owner_attest" ]] && continue # owned by fb4_rollback.sh (exact name only)
  [[ "$base" == "20261226100000_mc_p2a_send_path" ]] && continue # owned by mc_p2a_rollback.sh (exact name only)
  [[ "$base" == "20261226090000_mc_p1_multi_channel_enable" ]] && continue # owned by mc_p1_rollback.sh (exact name only)
  [[ "$base" == "20261224090000_cp09_delivery_analytics" ]] && continue # owned by cp09_b_rollback.sh (exact name only)
  [[ "${base%%_*}" > "${P1%%_*}" ]] && { echo "Migration $base is newer than phase 1 and not covered by cp08_phase1_rollback.sh" >&2; exit 1; }
done
# representative pre-phase-1 data (real CP06/CP07 fixtures incl. PQ deliveries + attempts), same suites cp07_rollback.sh uses; committed, so every table is compared
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99h0_cp06_legacy_fixture_wrappers.sql" 2>&1 && "${PSQL[@]}" -o /dev/null -f "$TESTS/99u_cp07_queue_schema.sql" 2>&1)" || { echo "$out" >&2; exit 1; }
# valid dynamic route through the EXISTING CP04.1 setter (Owner, authenticated role), exactly as 99zc 6a: the HUB's second channel is the route target
OWNER="00000000-0000-0000-0000-0000000c7a01"
read -r WS0 HUB0 PROJ0 CHX0 < <("${PSQL[@]}" -At -F ' ' -c "select h.workspace_id, h.id, h.project_id, (array_agg(c.id order by c.name))[2] from public.hubs h join public.social_channels c on c.hub_id = h.id where h.workspace_id = 'c7a00000-0000-0000-0000-000000000001' and h.name = 'C07 Hub' group by h.workspace_id, h.id, h.project_id")
[[ -n "$WS0" && -n "$HUB0" && -n "$PROJ0" && -n "$CHX0" ]] || { echo "fixture HUB with two channels not found" >&2; exit 1; }
"${PSQL[@]}" -c "set role authenticated; select set_config('request.jwt.claim.sub', '$OWNER', false); select public.set_pq_hub_enabled('$WS0', '$HUB0', true); select public.set_sports_delivery_route('$WS0', '$PROJ0', 'dynamic', '$CHX0');" >/dev/null
for t in public.hubs public.social_channels public.content_projects public.pq_deliveries public.pq_delivery_attempts contentpilot_private.sports_delivery_routes; do
  c="$("${PSQL[@]}" -At -c "select count(*) from $t")"
  [[ "$c" -gt 0 ]] || { echo "pre-phase-1 fixture is empty: $t (rollback evidence would be meaningless)" >&2; exit 1; }
  echo "  fixture rows before phase 1: $t=$c"
done
fingerprint_schema() {
  "${PSQL[@]}" -At <<'SQL'
select 'col|' || table_schema || '.' || table_name || '.' || column_name || '|' || data_type || '|' || is_nullable || '|' || coalesce(column_default, '')
  from information_schema.columns where table_schema in ('public', 'contentpilot_private')
union all
select 'rel|' || n.nspname || '.' || c.relname || '|' || c.relkind::text || '|rls=' || c.relrowsecurity::text || '|' || coalesce(c.relacl::text, '')
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('public', 'contentpilot_private') and c.relkind in ('r', 'v', 'S')
union all
select 'fn|' || n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')|' || md5(pg_get_functiondef(p.oid)) || '|' || coalesce(p.proacl::text, '')
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'contentpilot_private') and p.prokind = 'f'
   and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
union all
select 'pol|' || schemaname || '.' || tablename || '|' || policyname || '|' || cmd::text || '|' || array_to_string(roles, ',') || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '') from pg_policies
 where schemaname in ('public', 'contentpilot_private')
union all
select 'trg|' || c.relname || '|' || t.tgname || '|' || pg_get_triggerdef(t.oid) from pg_trigger t join pg_class c on c.oid = t.tgrelid
  join pg_namespace n on n.oid = c.relnamespace where not t.tgisinternal and n.nspname in ('public', 'contentpilot_private')
union all
select 'con|' || conrelid::regclass::text || '|' || conname || '|' || pg_get_constraintdef(oid) from pg_constraint
 where connamespace in ('public'::regnamespace, 'contentpilot_private'::regnamespace)
union all
select 'idx|' || schemaname || '.' || tablename || '|' || indexname || '|' || indexdef from pg_indexes where schemaname in ('public', 'contentpilot_private')
union all
select 'typ|' || n.nspname || '.' || t.typname || '|' || t.typtype::text from pg_type t join pg_namespace n on n.oid = t.typnamespace
 where n.nspname in ('public', 'contentpilot_private') and t.typtype in ('e', 'd', 'c') and not exists (select 1 from pg_class c where c.reltype = t.oid)
order by 1;
SQL
}
fingerprint_data() {
  "${PSQL[@]}" -At <<'SQL'
select 'data|' || table_schema || '.' || table_name || '|' ||
  (xpath('/row/c/text()', query_to_xml(format('select count(*)::text || ''/'' || md5(coalesce(string_agg(t::text, ''|'' order by t::text), '''')) as c from %I.%I t', table_schema, table_name), false, true, '')))[1]::text
  from information_schema.tables where table_schema in ('public', 'contentpilot_private') and table_type = 'BASE TABLE'
order by 1;
SQL
}
apply_p1() { "${PSQL[@]}" -f "$MIGRATIONS/$P1.sql"; }
rollback_p1() { "${PSQL[@]}" -f "$ROLLBACK/${P1}_down.sql"; }
assert_same() { # <expected> <actual> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical"
}

# phase-0 absence invariant at its own boundary: no CP08 relation or function exists before phase 1
n="$("${PSQL[@]}" -At -c "select (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('public','contentpilot_private') and c.relname like 'cp08\_%') + (select count(*) from pg_proc where proname like 'cp08\_%' and pronamespace in ('public'::regnamespace,'contentpilot_private'::regnamespace))")"
[[ "$n" == "0" ]] || { echo "CP08 objects exist before phase 1 (phase-0 absence invariant broken)" >&2; exit 1; }
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" ]] || { echo "Empty pre-phase-1 fingerprint" >&2; exit 1; }
grep -q 'pq_begin_send' "$WORK/schema0.txt" || { echo "CP07/phase-0 schema missing from the baseline" >&2; exit 1; }
# both exact DENY hooks and both FN12 functions are part of the catalog fingerprint
for fn in pq_send_authorization pq_release_authorization claim_social_deliveries finish_social_delivery; do
  [[ "$(grep -c "^fn|[a-z_]*\.$fn(" "$WORK/schema0.txt")" -ge 1 ]] || { echo "baseline fingerprint lacks function $fn" >&2; exit 1; }
done
# every table has a non-null count/md5 fingerprint (no silent exclusion, no NULL xpath result)
! grep -qv '^data|[a-z_]*\.[a-z0-9_]*|[0-9]*/[0-9a-f]\{32\}$' "$WORK/data0.txt" || { echo "baseline data fingerprint has an empty/invalid entry" >&2; exit 1; }
grep -q '^data|public\.pq_deliveries|[1-9]' "$WORK/data0.txt" || { echo "baseline PQ data fingerprint is empty" >&2; exit 1; }

apply_p1
fingerprint_schema >"$WORK/schema1.txt"
grep -q 'cp08_approvals' "$WORK/schema1.txt" || { echo "phase 1 objects missing after apply" >&2; exit 1; }
for fn in pq_send_authorization pq_release_authorization claim_social_deliveries finish_social_delivery guard_mode_route; do
  assert_same <(grep "^fn|[a-z_]*\.$fn(" "$WORK/schema0.txt") <(grep "^fn|[a-z_]*\.$fn(" "$WORK/schema1.txt") "function $fn unchanged by phase 1"
done
rollback_p1
fingerprint_schema >"$WORK/schema2.txt"
fingerprint_data >"$WORK/data2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog after down vs pre-phase-1"
assert_same "$WORK/data0.txt" "$WORK/data2.txt" "pre-existing table data after down"
apply_p1
fingerprint_schema >"$WORK/schema3.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema3.txt" "apply/down/apply catalog"

# Refusal while CP08 data exists. Every row is inserted with ORDINARY triggers/FKs from REAL committed CP06/CP07 fixture keys (approval binding from a real
# revision, event/evidence on a real delivery+attempt, project from hubs.project_id, the real dynamic route seeded above). session_replication_role=replica is
# used ONLY for privileged cleanup of immutable disposable rows (their guards forbid delete) and to restore the exact stop preimage.
# Every refusal must leave catalog AND data (all tables incl. PQ + CP08) untouched, and the clean state must be restorable.
read -r WS HUB CH DL AT < <("${PSQL[@]}" -At -F ' ' -c "select d.workspace_id, d.hub_id, d.channel_id, d.id, a.attempt_no from public.pq_delivery_attempts a join public.pq_deliveries d on d.id = a.delivery_id where d.hub_id = '$HUB0' order by d.id, a.attempt_no limit 1")
[[ -n "$WS" && -n "$HUB" && -n "$DL" && -n "$CH" ]] || { echo "no usable fixture delivery/attempt in the scratch database" >&2; exit 1; }
PROJ="$("${PSQL[@]}" -At -c "select project_id from public.hubs where id = '$HUB'")"
DAY="$("${PSQL[@]}" -At -c "select (clock_timestamp() at time zone 'Asia/Dubai')::date")"
# exact committed revision of the delivery's own variant (joined on every key); no match = test failure
read -r VAR REV STORY SNAP SHA PLAT < <("${PSQL[@]}" -At -F ' ' -c "select r.variant_id, r.revision, r.story_id, r.snapshot_id, r.content_sha256, s.platform from public.pq_deliveries d join public.cv_variant_revisions r on (r.workspace_id, r.hub_id, r.variant_id, r.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) join public.content_profile_snapshots s on (s.workspace_id, s.hub_id, s.id, s.channel_id) = (r.workspace_id, r.hub_id, r.snapshot_id, r.channel_id) where d.id = '$DL' and r.channel_id = d.channel_id limit 1")
[[ -n "$PROJ" && -n "$VAR" && -n "$REV" && -n "$STORY" && -n "$SNAP" && -n "$SHA" && -n "$PLAT" ]] || { echo "no committed variant revision/snapshot matches the fixture delivery (approval binding)" >&2; exit 1; }
n="$("${PSQL[@]}" -At -c "select count(*) from contentpilot_private.sports_delivery_routes where workspace_id = '$WS' and project_id = '$PROJ' and route = 'dynamic'")"
[[ "$n" == "1" ]] || { echo "fixture project has no dynamic route (needed for a valid reservation)" >&2; exit 1; }
RB="set session_replication_role = replica;"
fingerprint_data >"$WORK/data3.txt"
refuses() { # <label>
  fingerprint_data >"$WORK/data_pre.txt"
  if "${PSQL[@]}" -f "$ROLLBACK/${P1}_down.sql" 2>"$WORK/err.txt"; then echo "down did NOT refuse with $1" >&2; exit 1; fi
  grep -q 'refused' "$WORK/err.txt" || { echo "down failed for the wrong reason ($1)" >&2; cat "$WORK/err.txt" >&2; exit 1; }
  fingerprint_schema >"$WORK/schema4.txt"
  assert_same "$WORK/schema3.txt" "$WORK/schema4.txt" "catalog untouched after refused down ($1)"
  fingerprint_data >"$WORK/data_post.txt"
  assert_same "$WORK/data_pre.txt" "$WORK/data_post.txt" "all table data (incl. PQ + CP08) untouched after refused down ($1)"
}
clean() { "${PSQL[@]}" -c "$RB delete from $1"; }
"${PSQL[@]}" -c "insert into contentpilot_private.cp08_quota_ledger (workspace_id, scope_kind, project_id, dubai_day, cap) values ('$WS', 'fn12_project_day', '$PROJ', '$DAY', 1)"
refuses "quota ledger row"
# a valid event needs its parent ledger: refusal is shown for the legitimate ledger + reserved event pair (the deferred attempt FK is satisfied by the real attempt)
"${PSQL[@]}" -c "insert into contentpilot_private.cp08_quota_events (workspace_id, hub_id, project_id, delivery_id, attempt_no, scope_kind, scope_ref, dubai_day, kind) values ('$WS', '$HUB', '$PROJ', '$DL', $AT, 'fn12_project_day', '$PROJ', '$DAY', 'reserved')"
refuses "quota ledger + reserved event"
clean contentpilot_private.cp08_quota_events
clean contentpilot_private.cp08_quota_ledger
"${PSQL[@]}" -c "insert into public.cp08_abort_late_evidence (workspace_id, hub_id, project_id, delivery_id, attempt_no, dubai_day, external_post_id, state_at_report, incident_kind) values ('$WS', '$HUB', '$PROJ', '$DL', $AT, '$DAY', 'mock-post-1', 'sent', 'duplicate_after_sent')"
refuses "late-success evidence row (no ledger)"
clean public.cp08_abort_late_evidence
"${PSQL[@]}" -c "insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256) values ('$WS', '$HUB', '$VAR', $REV, '$STORY', '$CH', '$PLAT', '$SNAP', '$SHA')"
refuses "pending approval row"
clean public.cp08_approvals
# active stop through the ordinary guard (version +1); then metadata drift (inactive but version/reason changed); the exact preimage is restored for cleanup only
"${PSQL[@]}" -c "update public.cp08_stops set active = true, version = version + 1, reason_code = 'owner_stop' where hub_id = '$HUB' and scope_kind = 'hub'"
refuses "active stop"
"${PSQL[@]}" -c "update public.cp08_stops set active = false, version = version + 1 where hub_id = '$HUB' and scope_kind = 'hub'"
refuses "stop metadata drift (cleared, but version/reason changed)"
"${PSQL[@]}" -c "$RB update public.cp08_stops set active = false, version = 1, reason_code = null where hub_id = '$HUB' and scope_kind = 'hub'"
"${PSQL[@]}" -c "insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values ('$WS', '$HUB', true)"
refuses "enabled send switch"
"${PSQL[@]}" -c "delete from contentpilot_private.cp08_hub_settings"
"${PSQL[@]}" -c "insert into contentpilot_private.cp08_hub_settings (workspace_id, hub_id, send_enabled) values ('$WS', '$HUB', false)"
refuses "send-switch row (even disabled)"
"${PSQL[@]}" -c "delete from contentpilot_private.cp08_hub_settings"
"${PSQL[@]}" -c "insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, action, detail) values ('$WS', '$HUB', 'stop_set', '{\"code\":\"stop_set\"}')"
refuses "audit row"
clean contentpilot_private.cp08_audit_log
"${PSQL[@]}" -c "insert into public.cp08_channel_automation (workspace_id, hub_id, channel_id, participates) values ('$WS', '$HUB', '$CH', true)"
refuses "non-default channel automation"
clean public.cp08_channel_automation
fingerprint_data >"$WORK/data4.txt"
assert_same "$WORK/data3.txt" "$WORK/data4.txt" "data restored to the clean phase-1 state before the final down"
rollback_p1
fingerprint_schema >"$WORK/schema5.txt"
fingerprint_data >"$WORK/data5.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema5.txt" "catalog after final down"
assert_same "$WORK/data0.txt" "$WORK/data5.txt" "pre-existing table data (incl. PQ) after final down"
echo "  CP08 phase 1 rollback OK"
