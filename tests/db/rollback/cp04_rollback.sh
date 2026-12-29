#!/usr/bin/env bash
# CP04 rollback regression (DISPOSABLE databases only). Runs AFTER the normal suite and the concurrency tests (scripts/test-db.sh),
# in its OWN scratch database, so it can never disturb them and never touches anything but a throw-away database that this
# script creates and drops. It refuses to run if the scratch name collides with the main test database.
#
#   1. pre-CP04 schema (every migration older than the first CP04 one, incl. the before_* legacy-data hooks)  -> fingerprint F0
#   2. apply the 4 CP04 migrations, run the 4 CP04 down scripts in REVERSE order -> fingerprint must equal F0 (schema, grants,
#      policies, triggers, constraints, indexes, function bodies AND row counts/checksums of every legacy table)
#   3. re-apply the 4 CP04 migrations (re-applicability) and run the CP04 SQL suite (99d) on top of the legacy data
#   4. roll back again WITH CP04 data present -> schema fingerprint must equal F0 again
#
# The down scripts are never run against a real database by this repository: production's default rollback is APP-ONLY
# (deploy the previous code; the additive CP04 tables stay and keep their data). See docs/architecture/CP04_CHANNELS_AND_HUB_ACCESS.md.
set -euo pipefail

: "${TEST_DATABASE_URL:?TEST_DATABASE_URL (a DISPOSABLE database) is required}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATIONS="$ROOT/supabase/migrations"
ROLLBACK="$ROOT/supabase/rollback"
TESTS="$ROOT/tests/db"
FIRST_CP04="20261207090000"
# CP04 boundary: the last CP04 migration. Later migrations (CP04.1+) are NOT part of this test; they get their own rollback test
# (apply on top of CP04, roll back to the CP04 boundary). This keeps the CP04 coverage identical and explicit.
LAST_CP04="20261208100000"
CP041_MIGRATIONS=(20261209090000_cp04_1_roles_and_delivery_route 20261209120000_cp04_1_worker_route_credential 20261209150000_cp04_1_dynamic_activation 20261209180000_cp04_1_member_identities 20261209210000_cp04_1_claim_route_serialization)
# CP05 migrations are covered by their own rollback test (cp05_rollback.sh), which applies them on top of the full CP04.1 schema.
CP05_MIGRATIONS=(20261210090000_cp05_content_profiles)
CP06_MIGRATIONS=(20261211090000_cp06_variant_engine_core 20261211100000_cp06_variant_selection 20261211110000_cp06_generation_batches 20261211120000_cp06_budget_ledger 20261211130000_cp06_image_assets 20261211140000_cp06_image_blobs 20261211150000_cp06_image_limits 20261211160000_cp06_image_store_record 20261211170000_cp06_generation_result 20261211180000_cp06_image_no_search 20261211190000_cp06_qc_finalization 20261211200000_cp06_qc_integration 20261211210000_cp06_generation_inputs 20261211220000_cp06_image_completion_reads 20261211230000_cp06_generation_inputs_replay 20261211240000_cp06_variant_hashtags 20261211250000_cp06_source_rss_image 20261211260000_cp06_trusted_ingestion 20261211270000_cp06_ingestion_gate 20261211280000_cp06_retry 20261211290000_cp06_retry_limits 20261212090000_cp06_regression_warning 20261212100000_cp06_result_replay 20261212110000_cp06_entity_registry 20261212120000_cp06_source_rights 20261212130000_cp06_image_rights_guard 20261212140000_cp06_rights_final_gates 20261212150000_cp06_registry_claim_membership)
CP04_MIGRATIONS=(20261207090000_hub_access_control 20261207100000_social_channels 20261208090000_channel_group_rename 20261208100000_channel_credential_envelope_health_version)
SCRATCH="cp04_rollback_scratch"

# Same server/credentials as the main test database, different database name (works for URL and socket-style conninfo URLs).
SCRATCH_URL="$(printf '%s' "$TEST_DATABASE_URL" | sed -E "s#^(postgres(ql)?://[^/?]*/)[^?]*#\\1$SCRATCH#")"
if [[ "$SCRATCH_URL" == "$TEST_DATABASE_URL" ]]; then echo "Cannot derive a scratch database URL; refusing to run" >&2; exit 1; fi

ADMIN=(psql "$TEST_DATABASE_URL" -X -q -v ON_ERROR_STOP=1)
PSQL=(psql "$SCRATCH_URL" -X -q -v ON_ERROR_STOP=1)
cleanup() { "${ADMIN[@]}" -c "drop database if exists $SCRATCH with (force)" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "  creating scratch database $SCRATCH"
"${ADMIN[@]}" -c "drop database if exists $SCRATCH with (force)"
"${ADMIN[@]}" -c "create database $SCRATCH encoding 'UTF8' template template0 lc_collate 'C.UTF-8' lc_ctype 'C.UTF-8'" 2>/dev/null \
  || "${ADMIN[@]}" -c "create database $SCRATCH template template0 encoding 'UTF8'"
"${PSQL[@]}" -c "drop schema if exists public cascade; create schema public;"
"${PSQL[@]}" -f "$TESTS/00_supabase_shim.sql"

# --- 1. pre-CP04 schema + legacy data ---------------------------------------------------------------------------------------
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f")"
  [[ "${base%%_*}" < "$FIRST_CP04" ]] || continue
  hook="$TESTS/hooks/before_$base"
  if [[ -f "$hook" ]]; then "${PSQL[@]}" -o /dev/null -f "$hook" >/dev/null 2>&1; fi
  "${PSQL[@]}" -f "$f"
done
# Every migration from the first CP04 one onwards must be in CP04_MIGRATIONS (so a new one cannot silently skip this test).
for f in "$MIGRATIONS"/*.sql; do
  base="$(basename "$f" .sql)"
  [[ "${base%%_*}" < "$FIRST_CP04" ]] && continue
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
  [[ "${base%%_*}" > "$LAST_CP04" ]] && { printf '%s\n' "${CP041_MIGRATIONS[@]}" "${CP05_MIGRATIONS[@]}" "${CP06_MIGRATIONS[@]}" | grep -qx "$base" || { echo "Migration $base is covered by neither the CP04, CP04.1, CP05 nor CP06 rollback test" >&2; exit 1; }; continue; }
  printf '%s\n' "${CP04_MIGRATIONS[@]}" | grep -qx "$base" || { echo "Migration $base is not covered by the CP04 rollback test" >&2; exit 1; }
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

# Row count + content checksum of every table that exists BEFORE CP04 (legacy data must be byte-identical after a rollback).
fingerprint_data() {
  "${PSQL[@]}" -At <<'SQL'
select 'data|' || table_schema || '.' || table_name || '|' ||
  (xpath('/row/c/text()', query_to_xml(format('select count(*)::text || ''/'' || md5(coalesce(string_agg(t::text, ''|'' order by t::text), '''')) as c from %I.%I t', table_schema, table_name), false, true, '')))[1]::text
  from information_schema.tables where table_schema in ('public', 'contentpilot_private') and table_type = 'BASE TABLE'
  and table_name not in ('hub_members', 'hub_audit_events', 'channel_groups', 'social_channels', 'channel_group_members', 'channel_credentials')
order by 1;
SQL
}

apply_cp04() { for m in "${CP04_MIGRATIONS[@]}"; do "${PSQL[@]}" -f "$MIGRATIONS/$m.sql"; done; }
rollback_cp04() {
  local i
  for ((i = ${#CP04_MIGRATIONS[@]} - 1; i >= 0; i--)); do "${PSQL[@]}" -f "$ROLLBACK/${CP04_MIGRATIONS[$i]}_down.sql"; done
}
apply_cp041() { for m in "${CP041_MIGRATIONS[@]}"; do "${PSQL[@]}" -f "$MIGRATIONS/$m.sql"; done; }
rollback_cp041() {
  local i
  for ((i = ${#CP041_MIGRATIONS[@]} - 1; i >= 0; i--)); do "${PSQL[@]}" -f "$ROLLBACK/${CP041_MIGRATIONS[$i]}_down.sql"; done
}
assert_same() { # <expected file> <actual file> <label>
  if ! diff -u "$1" "$2" >"$WORK/diff.txt"; then echo "ROLLBACK REGRESSION: $3 differs from the pre-CP04 state:" >&2; head -60 "$WORK/diff.txt" >&2; exit 1; fi
  echo "  ok - $3 identical to the pre-CP04 state"
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"; cleanup' EXIT
fingerprint_schema >"$WORK/schema0.txt"
fingerprint_data >"$WORK/data0.txt"
[[ -s "$WORK/schema0.txt" && -s "$WORK/data0.txt" ]] || { echo "Empty pre-CP04 fingerprint" >&2; exit 1; }
# Legacy data must really exist, otherwise "unchanged" proves nothing.
grep -Eq '^data\|public\.hubs\|[1-9]' "$WORK/data0.txt" || { echo "Legacy fixture missing (no HUB rows)" >&2; exit 1; }

# --- 2. apply + roll back (reverse order) on the legacy database ------------------------------------------------------------
apply_cp04
"${PSQL[@]}" -At -c "select count(*) from pg_class where relname = 'social_channels' and relnamespace = 'public'::regnamespace" | grep -qx 1
echo "  applied CP04 migrations; rolling back in reverse order"
rollback_cp04
fingerprint_schema >"$WORK/schema1.txt"; fingerprint_data >"$WORK/data1.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema1.txt" "schema (tables, grants, policies, functions, triggers, constraints, types)"
assert_same "$WORK/data0.txt" "$WORK/data1.txt" "legacy data (row counts + checksums)"

# --- 2b. CP04.1 on top of CP04, rolled back to the exact CP04 state --------------------------------------------------------
apply_cp04
fingerprint_schema >"$WORK/cp04_schema.txt"
apply_cp041
rollback_cp041
fingerprint_schema >"$WORK/cp04_schema1.txt"
assert_same "$WORK/cp04_schema.txt" "$WORK/cp04_schema1.txt" "schema after CP04.1 apply + rollback (CP04 boundary)"
rollback_cp04

# --- 3. re-apply + CP04 suite on top of the legacy data --------------------------------------------------------------------
apply_cp04
apply_cp041
echo "  re-applied CP04 + CP04.1 migrations after rollback; running the CP04 and CP04.1 SQL suites"
for t in 99d_hub_access_channels.sql 99e_cp04_1_roles_and_route.sql 99f_cp04_1_worker_route.sql; do
  out="$("${PSQL[@]}" -o /dev/null -f "$TESTS/$t" 2>&1)" || { echo "$out" >&2; echo "CP04 suite $t failed on the re-applied schema" >&2; exit 1; }
  printf '%s\n' "$out" | grep -q 'ok - ' || { echo "$out" >&2; echo "CP04 suite $t produced no assertions" >&2; exit 1; }
done

# --- 4. rollback with CP04/CP04.1 data present (route is legacy again) -------------------------------------------------------
rollback_cp041
# quarantine: a channel-minted destination is kept (no data loss) but inert (disabled, never in Semi/Auto, so never claimable)
"${PSQL[@]}" -At -c "select count(*) from public.publishing_destinations where name like '[quarantined] %' and status = 'disabled'" | grep -qx '[1-9][0-9]*'
"${PSQL[@]}" -At -c "select count(*) from public.publishing_destinations d where d.name like '[quarantined] %' and (d.status <> 'disabled' or exists (select 1 from contentpilot_private.sports_automation_modes m where m.destination_id = d.id and m.mode <> 'off'))" | grep -qx 0
echo "  quarantined channel destinations are disabled and Off (inert), none deleted"
rollback_cp04
fingerprint_schema >"$WORK/schema2.txt"
assert_same "$WORK/schema0.txt" "$WORK/schema2.txt" "schema after rolling back with CP04 data present"
echo "  CP04 rollback regression passed (scratch database dropped on exit)"
