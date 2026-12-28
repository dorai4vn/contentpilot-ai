#!/usr/bin/env bash
# Multi-channel P1 (mc_p1_multi_channel_enable) rollback regression (DISPOSABLE databases only). Own scratch database.
#   0. every migration older than P1 (incl. CP09-B) + real CP06/CP07 fixtures -> catalog fingerprint F0 + data fingerprint; P1 RPCs ABSENT
#   1. apply P1: two RPCs + private cap helper + index added, guard/sync/pq_config_cap bodies replaced, Telegram-only CHECK dropped; data unchanged
#   2. down -> catalog == F0 and data identical; apply/down/apply catalog identical
set -euo pipefail
: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
P1="20261226090000_mc_p1_multi_channel_enable"
SCRATCH="mcp1_rollback_scratch"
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
# A migration newer than P1 cannot silently skip this test: it must be listed here explicitly when it exists.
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
  [[ "${base%%_*}" > "${P1%%_*}" ]] && { echo "Migration $base is newer than P1 and not covered by mc_p1_rollback.sh" >&2; exit 1; }
done
# representative pre-P1 data (real CP06/CP07 fixtures incl. channels, PQ deliveries + attempts), as cp09_b_rollback.sh
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99h0_cp06_legacy_fixture_wrappers.sql" 2>&1 && "${PSQL[@]}" -o /dev/null -f "$TESTS/99u_cp07_queue_schema.sql" 2>&1)" || { echo "$out" >&2; exit 1; }
for f in "$MIGRATIONS"/*.sql; do # the remaining pre-P1 migrations (CP08 phase 4+, CP09-B)
  base="$(basename "$f" .sql)"
  [[ "${base%%_*}" < "20261220090000" || ! "${base%%_*}" < "${P1%%_*}" ]] && continue
  "${PSQL[@]}" -f "$f"
done
for t in public.hubs public.social_channels public.pq_deliveries public.pq_delivery_attempts; do
  c="$("${PSQL[@]}" -At -c "select count(*) from $t")"
  [[ "$c" -gt 0 ]] || { echo "pre-P1 fixture is empty: $t (rollback evidence would be meaningless)" >&2; exit 1; }
  echo "  fixture rows before P1: $t=$c"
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
acl_ok() { # authenticated EXECUTE only on both RPCs; the cap helper is private
  local sig acl
  for sig in 'public.set_route_channel_enabled(uuid,uuid,boolean)' 'public.set_fanout_cap(uuid,integer)'; do
    acl="$("${PSQL[@]}" -At -c "select coalesce(proacl::text, 'NULL') from pg_proc where oid = '$sig'::regprocedure")"
    [[ "$acl" == *authenticated=X/* && "$acl" != *anon* && "$acl" != *service_role* && "$acl" != '{=X/'* && "$acl" != *',=X/'* ]] || { echo "unexpected ACL $sig: $acl" >&2; exit 1; }
  done
  [[ "$("${PSQL[@]}" -At -c "select has_function_privilege('authenticated', 'contentpilot_private.fanout_cap(uuid)', 'execute')::text")" == "false" ]] || { echo "cap helper is executable" >&2; exit 1; }
}
present() { "${PSQL[@]}" -At -c "select count(*) from pg_proc where proname in ('set_route_channel_enabled', 'set_fanout_cap', 'fanout_cap')"; }
[[ "$(present)" == "0" ]] || { echo "P1 functions exist before P1" >&2; exit 1; }
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" ]] || { echo "Empty pre-P1 fingerprint" >&2; exit 1; }
grep -q '^data|public\.social_channels|[1-9]' "$WORK/data0.txt" || { echo "baseline channel data fingerprint is empty" >&2; exit 1; }
apply_p1
fingerprint_schema >"$WORK/schema1.txt"
[[ "$(present)" == "3" ]] || { echo "P1 functions missing after apply" >&2; exit 1; }
grep -q 'social_channels_enabled_telegram_only' "$WORK/schema1.txt" && { echo "Telegram-only CHECK still present after apply" >&2; exit 1; }
acl_ok
fingerprint_data >"$WORK/data1.txt"
assert_same "$WORK/data0.txt" "$WORK/data1.txt" "data after apply (P1 writes no rows)"
rollback_p1
fingerprint_schema >"$WORK/schema2.txt"
fingerprint_data >"$WORK/data2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog (function bodies + ACL + constraints) after down vs pre-P1"
assert_same "$WORK/data0.txt" "$WORK/data2.txt" "pre-existing table data after down"
[[ "$(present)" == "0" ]] || { echo "P1 functions still present after down" >&2; exit 1; }
apply_p1
fingerprint_schema >"$WORK/schema3.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema3.txt" "apply/down/apply catalog"
acl_ok
echo "  multi-channel P1 rollback OK"
