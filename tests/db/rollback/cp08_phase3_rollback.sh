#!/usr/bin/env bash
# CP08 phase 3 (Stop / Channel Automation RPCs + private quota helpers) rollback regression (DISPOSABLE databases only). Own scratch database.
#   0. every migration older than phase 3 (CP07 + phases 0-2, hooks stay the exact DENY stubs) -> fingerprint F0; the 10 phase-3 functions are ABSENT
#   1. apply phase 3: ONLY those 10 functions appear (catalog fingerprint: every other function incl. both hooks/pq_begin_send/FN12 claim, all tables/policies/triggers identical)
#   2. down -> catalog == F0 and data identical; apply/down/apply identical
#   3. rows written through the RPCs (stop, channel config, audit) are RETAINED business data: down still succeeds and they remain; a re-apply keeps them
set -euo pipefail
: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
P3="20261219090000_cp08_phase3_stop_config_quota"
SCRATCH="cp08p3_rollback_scratch"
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
  [[ "${base%%_*}" < "${P3%%_*}" ]] || continue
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
  [[ "${base%%_*}" > "${P3%%_*}" ]] && { echo "Migration $base is newer than phase 3 and not covered by cp08_phase3_rollback.sh" >&2; exit 1; }
done
# representative pre-phase-3 data (real CP06/CP07 fixtures incl. PQ deliveries + attempts), same suites cp08_phase1_rollback.sh uses; committed, so every table is compared
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99h0_cp06_legacy_fixture_wrappers.sql" 2>&1 && "${PSQL[@]}" -o /dev/null -f "$TESTS/99u_cp07_queue_schema.sql" 2>&1)" || { echo "$out" >&2; exit 1; }
OWNER="00000000-0000-0000-0000-0000000c7a01"
read -r WS HUB PROJ CH < <("${PSQL[@]}" -At -F ' ' -c "select h.workspace_id, h.id, h.project_id, (array_agg(c.id order by c.name))[1] from public.hubs h join public.social_channels c on c.hub_id = h.id where h.workspace_id = 'c7a00000-0000-0000-0000-000000000001' and h.name = 'C07 Hub' group by h.workspace_id, h.id, h.project_id")
[[ -n "$WS" && -n "$HUB" && -n "$PROJ" && -n "$CH" ]] || { echo "fixture HUB with channels not found" >&2; exit 1; }
for t in public.hubs public.social_channels public.pq_deliveries public.pq_delivery_attempts public.cp08_stops; do
  c="$("${PSQL[@]}" -At -c "select count(*) from $t")"
  [[ "$c" -gt 0 ]] || { echo "pre-phase-3 fixture is empty: $t (rollback evidence would be meaningless)" >&2; exit 1; }
  echo "  fixture rows before phase 3: $t=$c"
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
P3FN="cp08_set_stop cp08_clear_stop cp08_effective_stop cp08_set_channel_automation cp08_set_channel_automation_bulk cp08_stop_write cp08_channel_config_apply cp08_fn12_used cp08_legacy_claims cp08_quota_reserve"
apply_p3() { "${PSQL[@]}" -f "$MIGRATIONS/$P3.sql"; }
rollback_p3() { "${PSQL[@]}" -f "$ROLLBACK/${P3}_down.sql"; }
assert_same() { # <expected> <actual> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical"
}

# absence proof at the phase-2 boundary
for fn in $P3FN; do
  n="$("${PSQL[@]}" -At -c "select count(*) from pg_proc where proname = '$fn' and pronamespace in ('public'::regnamespace,'contentpilot_private'::regnamespace)")"
  [[ "$n" == "0" ]] || { echo "phase-3 function $fn exists before phase 3" >&2; exit 1; }
done
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" ]] || { echo "Empty pre-phase-3 fingerprint" >&2; exit 1; }
for fn in pq_send_authorization pq_release_authorization pq_begin_send claim_social_deliveries claim_sports_auto_publish guard_mode_route set_sports_delivery_route; do
  [[ "$(grep -c "^fn|[a-z_]*\.$fn(" "$WORK/schema0.txt")" -ge 1 ]] || { echo "baseline fingerprint lacks function $fn" >&2; exit 1; }
done
grep -q '^data|public\.pq_deliveries|[1-9]' "$WORK/data0.txt" || { echo "baseline PQ data fingerprint is empty" >&2; exit 1; }
apply_p3
fingerprint_schema >"$WORK/schema1.txt"
for fn in $P3FN; do grep -q "^fn|[a-z_]*\.$fn(" "$WORK/schema1.txt" || { echo "phase 3 function $fn missing after apply" >&2; exit 1; }; done
# ONLY function lines were added: the old catalog is a subset (so no existing function/table/trigger/policy/ACL changed) and every addition is a phase-3 function
assert_same <(cat "$WORK/schema0.txt") <(grep -v -e "^fn|[a-z_]*\.\($(echo $P3FN | tr ' ' '|' | sed 's/|/\\|/g')\)(" -e 'cp08_quota_caps' "$WORK/schema1.txt") "catalog unchanged by phase 3 except the 10 added functions and the private cp08_quota_caps table (hooks, begin_send, FN12 claim, route/mode guards identical)"
[[ "$(grep -c '^fn|' "$WORK/schema1.txt")" == "$(( $(grep -c '^fn|' "$WORK/schema0.txt") + 10 ))" ]] || { echo "phase 3 added a number of functions other than 10" >&2; exit 1; }
rollback_p3
fingerprint_schema >"$WORK/schema2.txt"
fingerprint_data >"$WORK/data2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog after down vs pre-phase-3"
assert_same "$WORK/data0.txt" "$WORK/data2.txt" "pre-existing table data after down"
apply_p3
fingerprint_schema >"$WORK/schema3.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema3.txt" "apply/down/apply catalog"
# retention: real RPC writes (stop set on a channel, channel config) survive the down; re-apply is identical
"${PSQL[@]}" -c "set role authenticated; select set_config('request.jwt.claim.sub', '$OWNER', false); select public.cp08_set_stop('channel', '$CH', 1, 'maintenance'); select public.cp08_set_channel_automation('$CH', null, '{\"participates\":true,\"configured_mode\":\"semi\"}'::jsonb);" >/dev/null
[[ "$("${PSQL[@]}" -At -c "select count(*) from public.cp08_stops where active and scope_kind = 'channel'")" == "1" ]] || { echo "RPC stop write missing" >&2; exit 1; }
fingerprint_data | grep -v 'cp08_quota_caps' >"$WORK/data4.txt"
rollback_p3
fingerprint_schema >"$WORK/schema4.txt"
fingerprint_data | grep -v 'cp08_quota_caps' >"$WORK/data5.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema4.txt" "catalog after down with retained RPC data"
assert_same "$WORK/data4.txt" "$WORK/data5.txt" "RPC-written stop/config/audit rows retained by the down"
apply_p3
fingerprint_schema >"$WORK/schema5.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema5.txt" "re-apply catalog with retained data"
echo "  CP08 phase 3 rollback OK"
