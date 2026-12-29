#!/usr/bin/env bash
# CP08 phase 7.1-C (cp08_list_channel_page, additive read-only page RPC) rollback regression (DISPOSABLE databases only). Own scratch database.
#   0. every migration older than 7.1-C (CP07 + phases 0-5) -> catalog fingerprint F0 (function bodies + ACL, tables, policies, triggers) + data fingerprint; the RPC is ABSENT
#   1. apply 7.1-C: ONLY public.cp08_list_channel_page(uuid,uuid,integer,text,text,text,text,text,uuid,text) is added, ACL = authenticated EXECUTE only (no PUBLIC/anon/service_role); data unchanged
#   2. down -> catalog == F0 and data identical; apply/down/apply catalog identical
set -euo pipefail
: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
P71="20261223090000_cp08_list_channel_page"
P71A="20261222090000_cp08_read_effective_state"
SCRATCH="cp08p71c_rollback_scratch"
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
  [[ "${base%%_*}" < "20261220090000" ]] || continue
  hook="$TESTS/hooks/before_$base"
  if [[ -f "$hook" ]]; then "${PSQL[@]}" -o /dev/null -f "$hook" >/dev/null 2>&1; fi
  "${PSQL[@]}" -f "$f"
done
# A migration newer than 7.1-C cannot silently skip this test: it must be listed here explicitly when it exists.
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f" .sql)"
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
  [[ "${base%%_*}" > "${P71%%_*}" ]] && { echo "Migration $base is newer than 7.1-C and not covered by cp08_phase71c_rollback.sh" >&2; exit 1; }
done
# representative pre-7.1-C data (real CP06/CP07 fixtures incl. PQ deliveries + attempts), same suites cp08_phase5_rollback.sh uses; committed, so every table is compared
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99h0_cp06_legacy_fixture_wrappers.sql" 2>&1 && "${PSQL[@]}" -o /dev/null -f "$TESTS/99u_cp07_queue_schema.sql" 2>&1)" || { echo "$out" >&2; exit 1; }
"${PSQL[@]}" -f "$MIGRATIONS/20261220090000_cp08_phase4_send_authorization.sql" # phases 4, 5 and 7.1-C are part of the 7.1-C baseline
"${PSQL[@]}" -f "$MIGRATIONS/20261221090000_cp08_phase5_precall_check.sql"
"${PSQL[@]}" -f "$MIGRATIONS/$P71A.sql"
for t in public.hubs public.social_channels public.pq_deliveries public.pq_delivery_attempts public.cp08_stops; do
  c="$("${PSQL[@]}" -At -c "select count(*) from $t")"
  [[ "$c" -gt 0 ]] || { echo "pre-7.1-C fixture is empty: $t (rollback evidence would be meaningless)" >&2; exit 1; }
  echo "  fixture rows before 7.1-C: $t=$c"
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
FN="cp08_list_channel_page"
SIG="public.cp08_list_channel_page(uuid,uuid,integer,text,text,text,text,text,uuid,text)"
apply_71() { "${PSQL[@]}" -f "$MIGRATIONS/$P71.sql"; }
rollback_71() { "${PSQL[@]}" -f "$ROLLBACK/${P71}_down.sql"; }
assert_same() { # <expected> <actual> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical"
}
acl_ok() { # authenticated EXECUTE only: nothing for PUBLIC/anon/service_role
  local acl; acl="$("${PSQL[@]}" -At -c "select coalesce(proacl::text, 'NULL') from pg_proc where oid = '$SIG'::regprocedure")"
  [[ "$acl" == *authenticated=X/* && "$acl" != *anon* && "$acl" != *service_role* && "$acl" != '{=X/'* && "$acl" != *',=X/'* ]] || { echo "unexpected RPC ACL: $acl" >&2; exit 1; }
  [[ "$("${PSQL[@]}" -At -c "select has_function_privilege('anon', '$SIG', 'execute')::text || has_function_privilege('authenticated', '$SIG', 'execute')::text")" == "falsetrue" ]] || { echo "RPC execute privileges wrong" >&2; exit 1; }
}
[[ "$("${PSQL[@]}" -At -c "select count(*) from pg_proc where proname = '$FN'")" == "0" ]] || { echo "7.1-C function exists before 7.1-C" >&2; exit 1; }
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" ]] || { echo "Empty pre-7.1-C fingerprint" >&2; exit 1; }
grep -q '^data|public\.pq_deliveries|[1-9]' "$WORK/data0.txt" || { echo "baseline PQ data fingerprint is empty" >&2; exit 1; }
apply_71
fingerprint_schema >"$WORK/schema1.txt"
grep -q "^fn|public\.$FN(" "$WORK/schema1.txt" || { echo "7.1-C function missing after apply" >&2; exit 1; }
acl_ok
strip() { grep -v "^fn|public\.$FN(" "$1"; }
assert_same <(strip "$WORK/schema0.txt") <(strip "$WORK/schema1.txt") "catalog unchanged by 7.1-C except the new function"
[[ "$(grep -c '^fn|' "$WORK/schema1.txt")" == "$(( $(grep -c '^fn|' "$WORK/schema0.txt") + 1 ))" ]] || { echo "7.1-C added a number of functions other than 1" >&2; exit 1; }
fingerprint_data >"$WORK/data1.txt"
assert_same "$WORK/data0.txt" "$WORK/data1.txt" "data after apply (read-only RPC writes nothing)"
rollback_71
fingerprint_schema >"$WORK/schema2.txt"
fingerprint_data >"$WORK/data2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog (function bodies + ACL) after down vs pre-7.1-C"
assert_same "$WORK/data0.txt" "$WORK/data2.txt" "pre-existing table data after down"
[[ "$("${PSQL[@]}" -At -c "select count(*) from pg_proc where proname = '$FN'")" == "0" ]] || { echo "function still present after down" >&2; exit 1; }
apply_71
fingerprint_schema >"$WORK/schema3.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema3.txt" "apply/down/apply catalog"
acl_ok
echo "  CP08 7.1-C rollback OK"
