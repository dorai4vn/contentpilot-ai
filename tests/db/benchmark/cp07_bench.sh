#!/usr/bin/env bash
# CP07 design section 7 MOCK benchmark. Disposable database of scripts/test-db.sh only, synthetic data, publisher = in-process mock (a fixed sleep), NO network, no model, no provider.
# Matrix: 1 / 10 / 90 channels x 1, 2, 4, 8 workers (+ one recovery scenario). Every run: N jobs (default 100) on real CP06-pipeline fixtures through
# pq_claim_deliveries -> pq_begin_send -> mock -> pq_finish_delivery, CP08 hook = test allow, DEFAULT in-flight ceilings (channel 1 / HUB 2 / platform 4).
# Mock error mix (deterministic, by job number i: r = i*7919 mod 100): r<84 ok, <88 HTTP 429 (provider_429_rejects_telegram=1 so it retries), <92 HTTP 5xx, <96 timeout, else worker crash
# inside `sending` (never calls finish; lease_sending_s=5 lets the sweeper settle it). 5xx/timeout/crash must all end `outcome_unknown` and never be re-sent.
# Pass criteria are the INVARIANTS (0 duplicate claims, 0 bucket violations, outcome_unknown == injected, 0 resends). Throughput is MEASURED and printed, never asserted (design 7: no SLO).
# Output: one `BENCH_RESULT {json}` line per run on stdout; CP07_BENCH_OUT=<dir> also keeps the raw TSV logs + environment.json there.
set -euo pipefail
: "${TEST_DATABASE_URL:?}"
WS=c7a00000-0000-0000-0000-000000000001
OWNER=00000000-0000-0000-0000-0000000c7a01
DW=00000000-0000-0000-0000-0000000c7a11
N=${CP07_BENCH_N:-100}
CHANS=${CP07_BENCH_CHANNELS:-"1 10 90"}
WORKERS=${CP07_BENCH_WORKERS:-"1 2 4 8"}
RUN=${CP07_BENCH_RUN_ID:-$$_$(date +%s)}
TMP=/tmp/c7bench_$RUN; APP=c7b${RUN//[^0-9a-z]/}
OUT=${CP07_BENCH_OUT:-}
HERE="$(cd "$(dirname "$0")" && pwd)"; LIB="$HERE/../lib"
rm -rf "$TMP"; mkdir -m 700 "$TMP"
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
HOOK_DEF="$(q -c "select pg_get_functiondef('contentpilot_private.pq_send_authorization(uuid)'::regprocedure)")" # the EXACT installed hook, restored (never a re-written stub) at the end
restore_hook() { [ -n "${HOOK_DEF:-}" ] && q -c "$HOOK_DEF" >/dev/null; }
fail() { echo "ASSERTION FAILED: $*" >&2; exit 1; }
as() { printf '%s\n' "set role authenticated;" "select set_config('request.jwt.claim.sub','$1',false) \\g /dev/null"; }
w() { local app=$1; shift; PGAPPNAME=$app psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 <<SQL
$(as $DW)
set lock_timeout='20s'; set statement_timeout='30s';
$*
SQL
}
cleanup() {
  for j in $(jobs -p); do kill "$j" 2>/dev/null || true; done
  q -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${APP}%' and pid <> pg_backend_pid()" >/dev/null 2>&1 || true
  rm -rf "$TMP"
  restore_hook || true
  q -c "delete from contentpilot_private.pq_config where workspace_id='$WS'" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

wipe() { q <<SQL
set session_replication_role = replica;
delete from contentpilot_private.pq_dedup_tombstones where workspace_id='$WS';
delete from contentpilot_private.pq_channel_fair_state where workspace_id='$WS';
delete from contentpilot_private.pq_fair_state where workspace_id='$WS';
delete from public.pq_dead_letters where workspace_id='$WS';
delete from contentpilot_private.pq_attempt_fences where delivery_id in (select id from public.pq_deliveries where workspace_id='$WS');
delete from public.pq_delivery_attempts where workspace_id='$WS';
delete from contentpilot_private.pq_leases where delivery_id in (select id from public.pq_deliveries where workspace_id='$WS');
delete from public.pq_deliveries where workspace_id='$WS';
SQL
}
setcfg() { q -c "insert into contentpilot_private.pq_config (workspace_id, key, value) values ('$WS','$1',$2) on conflict (workspace_id, key) do update set value = $2"; }
# $1 name $2 slug $3 channels $4 first story number $5 telegram target base => hub id (same fixtures as cp07_queue.sh: real CP06 pipeline, no FK/trigger bypass)
mkhub() {
  local h c n=$4
  h=$(q -v hname="$1" -v hslug="$2" -v cnt="$3" -v tgbase="$5" -f "$LIB/cp07_hub.sql" | tail -1); [ -n "$h" ] || fail "mkhub $1: no hub id"
  for c in $(q -c "select id from public.social_channels where hub_id='$h' order by name"); do
    q -v hubc="$h" -v chx="$c" -v n="$n" -f "$LIB/cp07_one_channel.sql" >/dev/null || fail "mkhub $1: story $n failed"
    n=$((n + 1))
  done
  q <<SQL
$(as $OWNER)
select public.set_pq_hub_enabled('$WS','$h',true) \g /dev/null
SQL
  echo "$h"
}

[ -n "$(q -c "select 1 from public.workspaces where id='$WS'")" ] || fail "99u/99v fixture workspace not found (run after the SQL suites)"
echo "==> CP07 mock benchmark: building 3 HUBs x 30 channels of real pipeline fixtures"
T_FIX=$SECONDS
# re-runnable on the same disposable database: an already built bench HUB (same slug) is reused with its fixtures
HUBS_IDS=(); for k in 1 2 3; do HUBS_IDS+=("$(q -c "select id from public.hubs where workspace_id='$WS' and slug='c7a-bench-$k'")"); [ -n "${HUBS_IDS[-1]}" ] || HUBS_IDS[-1]="$(mkhub "Bench Hub $k" "c7a-bench-$k" 30 $((9000 + k * 100)) $((7000000000 + k * 100000000)))"; done
echo "fixtures ready in $((SECONDS - T_FIX))s"
HUBLIST=$(printf "'%s'," "${HUBS_IDS[@]}"); HUBLIST=${HUBLIST%,}
q -c "create or replace function contentpilot_private.pq_send_authorization(p_delivery_id uuid) returns text language sql stable security definer set search_path = '' as \$\$ select 'allow'::text \$\$"

# channel selection per scenario size: 1 = first channel of HUB 1; 10 = first 5 of HUB 1 and HUB 2; 90 = all (ordered by hub, name)
chanlist() {
  case $1 in
    1) q -c "select id from public.social_channels where hub_id='${HUBS_IDS[0]}' order by name limit 1";;
    10) q -c "(select id from public.social_channels where hub_id='${HUBS_IDS[0]}' order by name limit 5) union all (select id from public.social_channels where hub_id='${HUBS_IDS[1]}' order by name limit 5)";;
    90) q -c "select id from public.social_channels where hub_id in ($HUBLIST) order by hub_id, name";;
    *) fail "unsupported channel count $1";;
  esac
}

worker() { # $1 index; appends to $TMP/jobs.tsv.$1 and $TMP/claims.tsv.$1
  local id=$1 r c0 c1 j tsv did tok fen ch hub cls b b1 f f1 res key
  while :; do
    r=$(w ${APP}w$id "select clock_timestamp() as c0 \\gset
select public.pq_claim_deliveries('$WS',1)::text as j \\gset
select extract(epoch from :'c0'::timestamptz) || '|' || extract(epoch from clock_timestamp()) || '|' || :'j';") || { echo "claim failed" >>"$TMP/errors.$id"; break; }
    IFS='|' read -r c0 c1 j <<<"$r"
    if [ "$j" = "[]" ]; then
      printf '%s\t%s\t0\n' "$c0" "$c1" >>"$TMP/claims.tsv.$id"
      [ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and (state in ('leased','sending') or (state='queued' and attempt_count=0))")" = 0 ] && break
      sleep 0.05; continue
    fi
    printf '%s\t%s\t1\n' "$c0" "$c1" >>"$TMP/claims.tsv.$id"
    tsv=$(jq -r '.[0] | [.delivery_id, .lease_token, .fence, .channel_id, .hub_id] | @tsv' <<<"$j")
    IFS=$'\t' read -r did tok fen ch hub <<<"$tsv"
    cls=${CLS[$did]:-ok}; [ "$fen" = 1 ] || cls=ok # only the first lease of a job gets the injected fault; later attempts succeed
    b1=""; f1=""; res=ok
    if [ "$cls" = abandon_leased ]; then res=abandon
    else
      b=$(w ${APP}w$id "select public.pq_begin_send('$did','$tok',$fen)->>'result'") || b=ERR
      b1=$EPOCHREALTIME
      if [ "$b" != sending ]; then res=ERR; b1=""; echo "begin $b $did" >>"$TMP/errors.$id"
      else
        sleep 0.02 # mock publisher: fixed latency, no network
        case $cls in
          ok) f="select public.pq_finish_delivery('$did','$tok',$fen,'sent','bench-$did')";;
          rate_limited_429) f="select public.pq_finish_delivery('$did','$tok',$fen,'rate_limited',null,'http_429')";;
          http_5xx) f="select public.pq_finish_delivery('$did','$tok',$fen,'unknown',null,'http_5xx')";;
          timeout) f="select public.pq_finish_delivery('$did','$tok',$fen,'unknown',null,'timeout')";;
          crash_sending) f=""; res=crash;; # the worker dies here: no finish
        esac
        if [ -n "$f" ]; then w ${APP}w$id "$f" >/dev/null && f1=$EPOCHREALTIME || { res=ERR; echo "finish $did" >>"$TMP/errors.$id"; }; fi
      fi
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$did" "$ch" "$hub" "$fen" "$cls" "$c0" "$c1" "$b1" "$f1" "$res" >>"$TMP/jobs.tsv.$id"
  done
}

run_scenario() { # $1 channels $2 workers $3 mix(std|recovery) $4 jobs
  local C=$1 W=$2 mix=$3 n=$4 dir i r cls pids=() t0 t1 wall nhubs
  dir=$TMP/run_${mix}_c${C}_w${W}; mkdir -p "$dir"
  wipe
  q -c "delete from contentpilot_private.pq_config where workspace_id='$WS'"
  if [ "$mix" = recovery ]; then setcfg lease_leased_s 2; setcfg lease_sending_s 2; else setcfg lease_sending_s 5; fi
  setcfg provider_429_rejects_telegram 1
  chanlist "$C" >"$dir/channels.txt"; [ "$(wc -l <"$dir/channels.txt")" = "$C" ] || fail "scenario channels"
  nhubs=$(q -c "select count(distinct hub_id) from public.social_channels where id in ($(sed "s/.*/'&'/" "$dir/channels.txt" | paste -sd,))")
  # buckets of the bench scale (cp07_bench_stats.py BUCKETS): channel 5 @10/s, bot 10 @20/s, platform 10 @12/s, all full at start
  q <<SQL
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec)
  select '$WS', k.kind, c.id::text, k.cap, k.cap, k.rate from public.social_channels c, (values ('channel',5,10),('bot',10,20)) k (kind, cap, rate) where c.id in ($(sed "s/.*/'&'/" "$dir/channels.txt" | paste -sd,))
  on conflict (workspace_id, scope_kind, scope_key) do update set tokens=excluded.capacity, capacity=excluded.capacity, refill_per_sec=excluded.refill_per_sec, updated_at=clock_timestamp();
insert into contentpilot_private.pq_rate_buckets (workspace_id, scope_kind, scope_key, tokens, capacity, refill_per_sec) values ('$WS','platform','telegram',10,10,12)
  on conflict (workspace_id, scope_kind, scope_key) do update set tokens=10, capacity=10, refill_per_sec=12, updated_at=clock_timestamp();
create temp table ch as select c.id channel_id, row_number() over (order by c.hub_id, c.name) - 1 k from public.social_channels c where c.id in ($(sed "s/.*/'&'/" "$dir/channels.txt" | paste -sd,));
insert into public.pq_deliveries (id, workspace_id, hub_id, story_id, channel_id, platform, variant_id, repost_epoch, revision, snapshot_id, asset_id, spec_key, credential_version, idempotency_key)
select md5('cp07bench|$C|$mix|' || i)::uuid, '$WS', v.hub_id, v.story_id, v.channel_id, 'telegram', v.id, (i - 1) / $C, 1, r.snapshot_id, b.asset_id, b.spec_key, c.credential_version,
  encode(sha256(convert_to('$WS|' || v.hub_id || '|' || v.story_id || '|' || v.channel_id || '|' || ((i - 1) / $C), 'UTF8')), 'hex')
  from generate_series(1, $n) i join ch on ch.k = (i - 1) % $C
  join public.cv_variants v on v.channel_id = ch.channel_id join public.cv_variant_revisions r on (r.variant_id, r.revision) = (v.id, 1)
  join public.cv_variant_asset_bindings b on (b.variant_id, b.revision) = (v.id, 1) join public.social_channels c on c.id = v.channel_id;
update public.pq_deliveries d set state='queued', next_attempt_at = now() - interval '1 minute' - ($n - o.i) * interval '1 millisecond'
  from (select id, row_number() over (order by repost_epoch, id) i from public.pq_deliveries where workspace_id='$WS') o where d.id = o.id and d.state = 'held';
SQL
  [ "$(q -c "select count(*) from public.pq_deliveries where workspace_id='$WS' and state='queued'")" = "$n" ] || fail "scenario $C/$W: $n queued rows expected"
  # job number -> id -> injected class (deterministic)
  declare -gA CLS=()
  while IFS='|' read -r i did; do
    r=$(( (i * 7919) % 100 ))
    if [ "$mix" = recovery ]; then case $((i % 5)) in 1) cls=abandon_leased;; 2) cls=crash_sending;; *) cls=ok;; esac
    elif [ $r -lt 84 ]; then cls=ok; elif [ $r -lt 88 ]; then cls=rate_limited_429; elif [ $r -lt 92 ]; then cls=http_5xx; elif [ $r -lt 96 ]; then cls=timeout; else cls=crash_sending; fi
    CLS[$did]=$cls
  done < <(q -c "select i || '|' || md5('cp07bench|$C|$mix|' || i)::uuid from generate_series(1,$n) i")
  rm -f "$TMP"/jobs.tsv.* "$TMP"/claims.tsv.* "$TMP"/errors.*
  t0=$EPOCHREALTIME
  for i in $(seq "$W"); do worker "$i" & pids+=($!); done
  for p in "${pids[@]}"; do wait "$p" || fail "worker $p died"; done
  t1=$EPOCHREALTIME
  wall=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.3f", b-a}')
  cat "$TMP"/jobs.tsv.* >"$dir/jobs.tsv" 2>/dev/null || : >"$dir/jobs.tsv"; cat "$TMP"/claims.tsv.* >"$dir/claims.tsv"
  ls "$TMP"/errors.* >/dev/null 2>&1 && cat "$TMP"/errors.* >"$dir/errors.txt" || true
  q -F$'\t' -c "select id, state, attempt_count, coalesce(last_error_code,''), extract(epoch from updated_at) from public.pq_deliveries where workspace_id='$WS'" >"$dir/final.tsv"
  local att; att=$(q -c "select count(*) from public.pq_delivery_attempts where workspace_id='$WS'")
  # table / index sizes and row counts of every pq_ table at the end of the run
  q -c "select json_agg(json_build_object('table', t.n, 'rows', (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %s', t.q), false, true, '')))[1]::text::bigint, 'total_bytes', pg_total_relation_size(t.q::regclass), 'index_bytes', pg_indexes_size(t.q::regclass)) order by t.n)
        from (select c.relname n, format('%I.%I', ns.nspname, c.relname) q from pg_class c join pg_namespace ns on ns.oid = c.relnamespace where c.relkind = 'r' and c.relname like 'pq\_%' and ns.nspname in ('public','contentpilot_private')) t" >"$dir/sizes.json"
  local res; res=$(python3 -I "$HERE/cp07_bench_stats.py" "$dir" "$C" "$W" "$n" "$nhubs" "$wall" "$att") || fail "stats failed for $mix c$C w$W"
  echo "BENCH_RESULT $(jq -c --arg mix "$mix" --slurpfile s "$dir/sizes.json" '. + {mix: $mix, queue_and_table_sizes: $s[0]}' <<<"$res")"
  if [ -n "$OUT" ]; then mkdir -p "$OUT/run_${mix}_c${C}_w${W}"; cp "$dir"/* "$OUT/run_${mix}_c${C}_w${W}/"; echo "$res" >"$OUT/run_${mix}_c${C}_w${W}/result.json"; fi
  [ "$(jq '.violations | length' <<<"$res")" = 0 ] || fail "invariants broken in $mix c$C w$W: $(jq -c .violations <<<"$res")"
  rm -rf "$dir"
}

if [ -n "$OUT" ]; then
  mkdir -p "$OUT"
  jq -n --arg pg "$(q -c 'select version()')" --arg cpus "$(nproc)" --arg mem "$(awk '/MemTotal/{print $2" kB"}' /proc/meminfo)" --arg kernel "$(uname -sr)" --arg bash "$BASH_VERSION" \
    --arg maxc "$(q -c 'show max_connections')" --arg sb "$(q -c 'show shared_buffers')" --arg when "$(date -u +%FT%TZ)" --arg sha "$(git -C "$HERE" rev-parse HEAD 2>/dev/null || echo unknown)" \
    --argjson n "$N" '{postgres: $pg, cpus: ($cpus|tonumber), mem_total: $mem, kernel: $kernel, bash: $bash, max_connections: $maxc, shared_buffers: $sb, run_at_utc: $when, git_head: $sha, jobs_per_run: $n}' >"$OUT/environment.json"
fi
T_ALL=$SECONDS
for C in $CHANS; do for W in $WORKERS; do
  echo "-- bench: $C channel(s), $W worker(s), $N jobs"
  run_scenario "$C" "$W" std "$N"
done; done
echo "-- bench: recovery scenario (10 channels, 4 workers, 20 jobs; every 5th job abandoned while leased, every 5th+1 crashed inside sending; lease 2 s)"
run_scenario 10 4 recovery 20
wipe
echo "ok - CP07 mock benchmark: $(( $(echo $CHANS | wc -w) * $(echo $WORKERS | wc -w) )) matrix runs + 1 recovery run, invariants held (0 duplicate claims, 0 bucket violations, outcome_unknown == injected, 0 resends), $((SECONDS - T_ALL))s"
