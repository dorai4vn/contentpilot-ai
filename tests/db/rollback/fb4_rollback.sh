#!/usr/bin/env bash
# Facebook FB4 (fb4_facebook_publish_owner_attest) rollback regression (DISPOSABLE databases only). Own scratch database.
#   0. every migration older than FB4 (incl. P1-P4c, FB1, FB3) + real CP06/CP07 fixtures -> catalog fingerprint F0 + data fingerprint
#   1. apply FB4: record_channel_health keeps a non-Owner's Facebook 'indicated' out (body change only, no data change)
#   2. down -> catalog == F0 (body + ACL), data identical; apply/down/apply catalog identical
set -euo pipefail
: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
FB4="20261229090000_fb4_facebook_publish_owner_attest"
SCRATCH="fb4_rollback_scratch"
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
# A migration newer than FB4 cannot silently skip this test: it must be listed here explicitly when it exists.
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f" .sql)"
  [[ "${base%%_*}" > "${FB4%%_*}" ]] && { echo "Migration $base is newer than FB4 and not covered by fb4_rollback.sh" >&2; exit 1; }
done
# representative pre-FB4 data (real CP06/CP07 fixtures incl. channels, PQ deliveries + attempts), as cp09_b_rollback.sh
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99h0_cp06_legacy_fixture_wrappers.sql" 2>&1 && "${PSQL[@]}" -o /dev/null -f "$TESTS/99u_cp07_queue_schema.sql" 2>&1)" || { echo "$out" >&2; exit 1; }
for f in "$MIGRATIONS"/*.sql; do # the remaining pre-FB4 migrations (CP08 phase 4+, CP09-B, multi-channel, FB1, FB3)
  base="$(basename "$f" .sql)"
  [[ "${base%%_*}" < "20261220090000" || ! "${base%%_*}" < "${FB4%%_*}" ]] && continue
  "${PSQL[@]}" -f "$f"
done
for t in public.hubs public.social_channels public.pq_deliveries public.pq_delivery_attempts; do
  c="$("${PSQL[@]}" -At -c "select count(*) from $t")"
  [[ "$c" -gt 0 ]] || { echo "pre-FB4 fixture is empty: $t (rollback evidence would be meaningless)" >&2; exit 1; }
  echo "  fixture rows before FB4: $t=$c"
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
apply_fb4() { "${PSQL[@]}" -f "$MIGRATIONS/$FB4.sql"; }
rollback_fb4() { "${PSQL[@]}" -f "$ROLLBACK/${FB4}_down.sql"; }
assert_same() { # <expected> <actual> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical"
}
acl_ok() { # authenticated EXECUTE only, before FB4, after apply and after down
  local acl
  acl="$("${PSQL[@]}" -At -c "select coalesce(proacl::text, 'NULL') from pg_proc where oid = 'public.record_channel_health(uuid,uuid,uuid,integer,text,text,text,text,text)'::regprocedure")"
  [[ "$acl" == *authenticated=X/* && "$acl" != *anon* && "$acl" != *service_role* && "$acl" != '{=X/'* && "$acl" != *',=X/'* ]] || { echo "unexpected ACL record_channel_health: $acl" >&2; exit 1; }
}
gated() { "${PSQL[@]}" -At -c "select count(*) from pg_proc where proname = 'record_channel_health' and prosrc like '%FB4:%'"; }
acl_ok
[[ "$(gated)" == "0" ]] || { echo "FB4 body present before FB4" >&2; exit 1; }
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" ]] || { echo "Empty pre-FB4 fingerprint" >&2; exit 1; }
grep -q '^data|public\.social_channels|[1-9]' "$WORK/data0.txt" || { echo "baseline channel data fingerprint is empty" >&2; exit 1; }
apply_fb4
fingerprint_schema >"$WORK/schema1.txt"
[[ "$(gated)" == "1" ]] || { echo "FB4 body missing after apply" >&2; exit 1; }
acl_ok
fingerprint_data >"$WORK/data1.txt"
assert_same "$WORK/data0.txt" "$WORK/data1.txt" "data after apply (FB4 changes no row)"
rollback_fb4
fingerprint_schema >"$WORK/schema2.txt"
fingerprint_data >"$WORK/data2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog (function body + ACL) after down vs pre-FB4"
assert_same "$WORK/data0.txt" "$WORK/data2.txt" "pre-existing table data after down"
[[ "$(gated)" == "0" ]] || { echo "FB4 body survives down" >&2; exit 1; }
acl_ok
apply_fb4
fingerprint_schema >"$WORK/schema3.txt"
assert_same "$WORK/schema1.txt" "$WORK/schema3.txt" "apply/down/apply catalog"
echo "  Facebook FB4 Owner-only publish attest rollback OK"
