#!/usr/bin/env bash
# CP08 phase 2 (Semi approval RPCs + pq_release + supersede revoke) rollback regression (DISPOSABLE databases only). Own scratch database, never the main test database.
#   0. everything older than the phase-2 migration (CP07 + phase 0 + phase 1, hooks stay the exact DENY stubs) -> fingerprint F0; phase-1 boundary: the 6 phase-2 functions are ABSENT
#   1. apply phase 2, run its down script -> catalog fingerprint (columns, ACLs, RLS, policies, functions incl. the exact CP07 pq_supersede_revision body/ACL, triggers, constraints, indexes) == F0; data identical
#   2. apply/down/apply: the second apply is identical to the first
#   3. down REFUSES while a pending/approved approval exists (nothing dropped, data untouched); terminal approvals are RETAINED business data (rev. 5 §16: approvals/audit are never deleted by a down) and the down still succeeds
set -euo pipefail
: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
P2="20261218090000_cp08_phase2_approvals_release"
SCRATCH="cp08p2_rollback_scratch"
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
  [[ "${base%%_*}" < "${P2%%_*}" ]] || continue
  hook="$TESTS/hooks/before_$base"
  if [[ -f "$hook" ]]; then "${PSQL[@]}" -o /dev/null -f "$hook" >/dev/null 2>&1; fi
  "${PSQL[@]}" -f "$f"
done
# A migration newer than phase 2 cannot silently skip this test: it must be listed here explicitly when it exists.
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f" .sql)"
  [[ "$base" == "20261219090000_cp08_phase3_stop_config_quota" || "$base" == "20261220090000_cp08_phase4_send_authorization" || "$base" == "20261221090000_cp08_phase5_precall_check" ]] && continue # owned by cp08_phase3/4_rollback.sh (exact names only)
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
  [[ "${base%%_*}" > "${P2%%_*}" ]] && { echo "Migration $base is newer than phase 2 and not covered by cp08_phase2_rollback.sh" >&2; exit 1; }
done
# representative pre-phase-2 data (real CP06/CP07 fixtures incl. PQ deliveries + attempts), same suites cp08_phase1_rollback.sh uses; committed, so every table is compared
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99h0_cp06_legacy_fixture_wrappers.sql" 2>&1 && "${PSQL[@]}" -o /dev/null -f "$TESTS/99u_cp07_queue_schema.sql" 2>&1)" || { echo "$out" >&2; exit 1; }
OWNER="00000000-0000-0000-0000-0000000c7a01"
read -r WS HUB PROJ CH < <("${PSQL[@]}" -At -F ' ' -c "select h.workspace_id, h.id, h.project_id, (array_agg(c.id order by c.name))[1] from public.hubs h join public.social_channels c on c.hub_id = h.id where h.workspace_id = 'c7a00000-0000-0000-0000-000000000001' and h.name = 'C07 Hub' group by h.workspace_id, h.id, h.project_id")
[[ -n "$WS" && -n "$HUB" && -n "$PROJ" && -n "$CH" ]] || { echo "fixture HUB with channels not found" >&2; exit 1; }
for t in public.hubs public.social_channels public.pq_deliveries public.pq_delivery_attempts public.cp08_stops; do
  c="$("${PSQL[@]}" -At -c "select count(*) from $t")"
  [[ "$c" -gt 0 ]] || { echo "pre-phase-2 fixture is empty: $t (rollback evidence would be meaningless)" >&2; exit 1; }
  echo "  fixture rows before phase 2: $t=$c"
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
P2FN="cp08_request_approval cp08_approve cp08_reject_approval cp08_revoke_approval cp08_approve_bulk pq_release cp08_approval_audit cp08_approval_close cp08_revoke_stale_on_pointer cp08_submit_human_edit cp08_record_edit_qc"
apply_p2() { "${PSQL[@]}" -f "$MIGRATIONS/$P2.sql"; }
rollback_p2() { "${PSQL[@]}" -f "$ROLLBACK/${P2}_down.sql"; }
assert_same() { # <expected> <actual> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical"
}

# phase-1 boundary absence proof: the phase-2 functions do NOT exist yet (old absence proof stays strict at its own boundary)
for fn in $P2FN; do
  n="$("${PSQL[@]}" -At -c "select count(*) from pg_proc where proname = '$fn' and pronamespace in ('public'::regnamespace,'contentpilot_private'::regnamespace)")"
  [[ "$n" == "0" ]] || { echo "phase-2 function $fn exists before phase 2 (phase-1 absence invariant broken)" >&2; exit 1; }
done
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" ]] || { echo "Empty pre-phase-2 fingerprint" >&2; exit 1; }
grep -q 'cp08_approvals' "$WORK/schema0.txt" || { echo "phase-1 schema missing from the baseline" >&2; exit 1; }
# both exact DENY hooks, the FN12 functions and the CP07 supersede are part of the catalog fingerprint
for fn in pq_send_authorization pq_release_authorization claim_social_deliveries finish_social_delivery pq_supersede_revision; do
  [[ "$(grep -c "^fn|[a-z_]*\.$fn(" "$WORK/schema0.txt")" -ge 1 ]] || { echo "baseline fingerprint lacks function $fn" >&2; exit 1; }
done
! grep -qv '^data|[a-z_]*\.[a-z0-9_]*|[0-9]*/[0-9a-f]\{32\}$' "$WORK/data0.txt" || { echo "baseline data fingerprint has an empty/invalid entry" >&2; exit 1; }
grep -q '^data|public\.pq_deliveries|[1-9]' "$WORK/data0.txt" || { echo "baseline PQ data fingerprint is empty" >&2; exit 1; }

apply_p2
fingerprint_schema >"$WORK/schema1.txt"
for fn in $P2FN; do
  grep -q "^fn|[a-z_]*\.$fn(" "$WORK/schema1.txt" || { echo "phase 2 function $fn missing after apply" >&2; exit 1; }
done
# the DENY hooks and every other function stay byte-identical; ONLY pq_supersede_revision body changes (same signature + ACL)
for fn in pq_send_authorization pq_release_authorization claim_social_deliveries finish_social_delivery pq_begin_send guard_mode_route; do
  assert_same <(grep "^fn|[a-z_]*\.$fn(" "$WORK/schema0.txt") <(grep "^fn|[a-z_]*\.$fn(" "$WORK/schema1.txt") "function $fn unchanged by phase 2"
done
[[ "$(grep '^fn|[a-z_]*\.pq_supersede_revision(' "$WORK/schema0.txt" | cut -d'|' -f2,4)" == "$(grep '^fn|[a-z_]*\.pq_supersede_revision(' "$WORK/schema1.txt" | cut -d'|' -f2,4)" ]] \
  || { echo "pq_supersede_revision signature/ACL changed by phase 2" >&2; exit 1; }
[[ "$(grep '^fn|[a-z_]*\.pq_supersede_revision(' "$WORK/schema0.txt" | cut -d'|' -f3)" != "$(grep '^fn|[a-z_]*\.pq_supersede_revision(' "$WORK/schema1.txt" | cut -d'|' -f3)" ]] \
  || { echo "pq_supersede_revision body NOT changed by phase 2 (revoke path missing)" >&2; exit 1; }
# no table/column/policy change: only fn lines may differ
# the ONLY allowed non-function change is the exact H2 pointer trigger
[[ "$(grep -c '^trg|cv_variants|cv_variants_cp08_revoke_stale|.*AFTER UPDATE OF active_revision ON public.cv_variants FOR EACH ROW WHEN ((old.active_revision IS DISTINCT FROM new.active_revision)) EXECUTE FUNCTION contentpilot_private.cp08_revoke_stale_on_pointer()' "$WORK/schema1.txt")" == "1" ]] || { echo "H2 trigger missing/different after phase 2 apply" >&2; exit 1; }
! grep -q 'cv_variants_cp08_revoke_stale' "$WORK/schema0.txt" || { echo "H2 trigger present before phase 2" >&2; exit 1; }
! grep -q 'cp08_revision_authors' "$WORK/schema0.txt" || { echo "E1 authorship table present before phase 2" >&2; exit 1; }
[[ "$(grep -c 'cp08_revision_authors' "$WORK/schema1.txt")" -ge 5 ]] || { echo "E1 authorship table (columns/PK/FK/triggers/policy) missing after phase 2 apply" >&2; exit 1; }
grep -q 'cp08_revision_authors_immutable' "$WORK/schema1.txt" || { echo "E1 authorship immutability trigger missing" >&2; exit 1; }
# the ONLY other allowed non-function change is the E1 provenance table cp08_revision_authors (all of its catalog lines)
assert_same <(grep -v '^fn|' "$WORK/schema0.txt") <(grep -v '^fn|\|^trg|cv_variants|cv_variants_cp08_revoke_stale|\|cp08_revision_authors' "$WORK/schema1.txt") "non-function catalog unchanged by phase 2 (except the exact H2 trigger and the E1 authorship table)"
rollback_p2
fingerprint_schema >"$WORK/schema2.txt"
fingerprint_data >"$WORK/data2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog after down vs pre-phase-2 (incl. exact CP07 pq_supersede_revision body + ACL)"
assert_same "$WORK/data0.txt" "$WORK/data2.txt" "pre-existing table data after down"
apply_p2
fingerprint_schema >"$WORK/schema3.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema3.txt" "apply/down/apply catalog"

# Refusal + retention. Rows use ORDINARY triggers/FKs from a REAL committed revision of a fixture delivery's variant. session_replication_role=replica is used
# ONLY for privileged cleanup of disposable rows whose guards forbid delete.
read -r DL < <("${PSQL[@]}" -At -F ' ' -c "select d.id from public.pq_deliveries d where d.hub_id = '$HUB' order by d.id limit 1")
read -r VAR REV STORY SNAP SHA PLAT CHN < <("${PSQL[@]}" -At -F ' ' -c "select r.variant_id, r.revision, r.story_id, r.snapshot_id, r.content_sha256, s.platform, r.channel_id from public.pq_deliveries d join public.cv_variant_revisions r on (r.workspace_id, r.hub_id, r.variant_id, r.revision) = (d.workspace_id, d.hub_id, d.variant_id, d.revision) join public.content_profile_snapshots s on (s.workspace_id, s.hub_id, s.id, s.channel_id) = (r.workspace_id, r.hub_id, r.snapshot_id, r.channel_id) where d.id = '$DL' and r.channel_id = d.channel_id limit 1")
[[ -n "$VAR" && -n "$REV" && -n "$STORY" && -n "$SNAP" && -n "$SHA" && -n "$PLAT" && -n "$CHN" ]] || { echo "no committed variant revision/snapshot matches the fixture delivery (approval binding)" >&2; exit 1; }
RB="set session_replication_role = replica;"
INS="insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256"
VALS="'$WS', '$HUB', '$VAR', $REV, '$STORY', '$CHN', '$PLAT', '$SNAP', '$SHA'"
fingerprint_data >"$WORK/data3.txt"
refuses() { # <label>
  fingerprint_data >"$WORK/data_pre.txt"
  if "${PSQL[@]}" -f "$ROLLBACK/${P2}_down.sql" 2>"$WORK/err.txt"; then echo "down did NOT refuse with $1" >&2; exit 1; fi
  grep -q 'refused' "$WORK/err.txt" || { echo "down failed for the wrong reason ($1)" >&2; cat "$WORK/err.txt" >&2; exit 1; }
  fingerprint_schema >"$WORK/schema4.txt"
  assert_same "$WORK/schema3.txt" "$WORK/schema4.txt" "catalog untouched after refused down ($1)"
  fingerprint_data >"$WORK/data_post.txt"
  assert_same "$WORK/data_pre.txt" "$WORK/data_post.txt" "all table data untouched after refused down ($1)"
}
"${PSQL[@]}" -c "$INS) values ($VALS)"
refuses "pending approval"
"${PSQL[@]}" -c "$RB update public.cp08_approvals set status = 'approved', approver_id = '$OWNER', revision_author_id = '$OWNER', self_approved = true, decided_at = now()"
refuses "approved approval"
# terminal approval: retained business data; down succeeds, catalog returns to F0, the row is still there, and a re-apply keeps it
"${PSQL[@]}" -c "$RB update public.cp08_approvals set status = 'rejected'"
rollback_p2
fingerprint_schema >"$WORK/schema5.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema5.txt" "catalog after down with a retained terminal approval"
[[ "$("${PSQL[@]}" -At -c "select count(*) from public.cp08_approvals where status = 'rejected'")" == "1" ]] || { echo "terminal approval NOT retained by the down" >&2; exit 1; }
apply_p2
fingerprint_schema >"$WORK/schema6.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema6.txt" "re-apply catalog with retained data"
"${PSQL[@]}" -c "$RB delete from public.cp08_approvals"
fingerprint_data >"$WORK/data4.txt"
assert_same "$WORK/data3.txt" "$WORK/data4.txt" "data restored to the clean phase-2 state before the final down"
rollback_p2
fingerprint_schema >"$WORK/schema7.txt"
fingerprint_data >"$WORK/data7.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema7.txt" "catalog after final down"
assert_same "$WORK/data0.txt" "$WORK/data7.txt" "pre-existing table data after final down"
echo "  CP08 phase 2 rollback OK"
