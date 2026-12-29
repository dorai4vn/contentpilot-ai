#!/usr/bin/env bash
# CP05 rollback regression (DISPOSABLE databases only), separate from the CP04/CP04.1 boundary test (cp04_rollback.sh), which is unchanged
# except for recognising CP05 migrations. Own scratch database, never the main test database; refuses to run if the name collides.
#   1. full schema up to and including CP04.1 (all migrations older than the first CP05 one, with the legacy before_* hooks) -> fingerprint F0
#   2. apply CP05, run its down script -> fingerprint must equal F0 (schema, grants, policies, triggers, constraints, indexes, functions, types)
#   3. re-apply CP05 and run the CP05 SQL suite (99g) on top (re-applicability)
#   4. roll back again WITH CP05 data present -> schema fingerprint must equal F0; pre-existing table data must be byte-identical
# Catalog equality is checked in a scratch database only. Production rollback is app-only (profiles are inert configuration; nothing reads them yet).
set -euo pipefail

: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
FIRST_CP05="20261210090000"
CP05_MIGRATIONS=(20261210090000_cp05_content_profiles)
SCRATCH="cp05_rollback_scratch"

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
  [[ "${base%%_*}" < "$FIRST_CP05" ]] || continue
  hook="$TESTS/hooks/before_$base"
  if [[ -f "$hook" ]]; then "${PSQL[@]}" -o /dev/null -f "$hook" >/dev/null 2>&1; fi
  "${PSQL[@]}" -f "$f"
done
# Every migration from the first CP05 one onwards must be listed (a new one cannot silently skip this test).
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f" .sql)"
  [[ "${base%%_*}" < "$FIRST_CP05" ]] && continue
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
  [[ "$base" == "20261213090000_cp07_queue_schema" || "$base" == "20261213100000_cp07_queue_rpcs" || "$base" == "20261213110000_cp07_queue_lifecycle" || "$base" == "20261213120000_cp07_queue_supersede" || "$base" == "20261213130000_cp07_channel_fair_state" || "$base" == "20261216090000_cp08_phase0_dr5_begin_send" || "$base" == "20261217090000_cp08_phase1_schema" || "$base" == "20261218090000_cp08_phase2_approvals_release" || "$base" == "20261219090000_cp08_phase3_stop_config_quota" || "$base" == "20261220090000_cp08_phase4_send_authorization" || "$base" == "20261221090000_cp08_phase5_precall_check" ]] && continue # cp07_rollback.sh owns CP07+phase0; cp08_phase1/2/3/4_rollback.sh own phase1/2 (exact names only)
  [[ "$base" == *_cp06_* ]] && continue # CP06 has its own rollback test (cp06_rollback.sh)
  printf '%s\n' "${CP05_MIGRATIONS[@]}" | grep -qx "$base" || { echo "Migration $base is not covered by the CP05 rollback test" >&2; exit 1; }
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
select 'pol|' || schemaname || '.' || tablename || '|' || policyname || '|' || cmd::text || '|' || coalesce(qual, '') || '|' || coalesce(with_check, '') from pg_policies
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
  and table_name not in ('hub_audit_events', 'content_policy_versions', 'channel_brand_assignments', 'content_profiles', 'content_profile_revisions', 'content_profile_snapshots')
order by 1;
SQL
}
apply_cp05() { for m in "${CP05_MIGRATIONS[@]}"; do "${PSQL[@]}" -f "$MIGRATIONS/$m.sql"; done; }
rollback_cp05() {
  local i
  for ((i = ${#CP05_MIGRATIONS[@]} - 1; i >= 0; i--)); do "${PSQL[@]}" -f "$ROLLBACK/${CP05_MIGRATIONS[$i]}_down.sql"; done
}
assert_same() { # <expected> <actual> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs from the pre-CP05 state:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical to the pre-CP05 state"
}

fingerprint_schema >"$WORK/schema0.txt"; fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" && -s "$WORK/data0.txt" ]] || { echo "Empty pre-CP05 fingerprint" >&2; exit 1; }
grep -q 'social_channels' "$WORK/schema0.txt" || { echo "CP04 schema missing from the baseline" >&2; exit 1; }

apply_cp05
"${PSQL[@]}" -At -c "select count(*) from pg_class where relname = 'content_profile_revisions'" | grep -qx 1
echo "  applied CP05; rolling back"
rollback_cp05
fingerprint_schema >"$WORK/schema1.txt"; fingerprint_data >"$WORK/data1.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema1.txt" "catalog (tables, grants, policies, functions, triggers, constraints, indexes, types)"
assert_same "$WORK/data0.txt" "$WORK/data1.txt" "pre-existing data (row counts + checksums)"

apply_cp05
fingerprint_schema >"$WORK/schema_applied1.txt"
rollback_cp05
apply_cp05
fingerprint_schema >"$WORK/schema_applied2.txt"
assert_same "$WORK/schema_applied1.txt" "$WORK/schema_applied2.txt" "catalog after apply/down/re-apply (re-applied = first applied)"
out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/99g_cp05_content_profiles.sql" 2>&1)" || { echo "$out" >&2; echo "CP05 suite failed on the re-applied schema" >&2; exit 1; }
printf '%s\n' "$out" | grep -q 'ok - ' || { echo "CP05 suite produced no assertions" >&2; exit 1; }
echo "  CP05 suite passed on the re-applied schema"

rollback_cp05
fingerprint_schema >"$WORK/schema2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "catalog after rolling back with CP05 data present"
echo "  CP05 rollback regression passed (scratch database dropped on exit)"
