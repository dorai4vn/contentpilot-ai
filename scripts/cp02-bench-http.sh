#!/usr/bin/env bash
# CP02 v3: REAL PostgREST HTTP timings of the Newsroom requests on a DISPOSABLE stack (local containers; random JWT secret;
# no Supabase project, no network service). Seeds the same 12k fixture, measures BEFORE and AFTER the proposed single index.
# Usage: PG_MAJOR=17 bash scripts/cp02-bench-http.sh <out-dir>     (needs docker, psql, python3; images from docker.io)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; B="$ROOT/docs/benchmarks/cp02"
OUT="${1:?out dir}"; mkdir -p "$OUT"; MAJOR="${PG_MAJOR:-17}"; PGPORT_="${BENCH_PG_PORT:-54417}"; API="${BENCH_API_PORT:-3017}"
cleanup() { docker rm -f cp02-pg cp02-pgrst >/dev/null 2>&1 || true; }; trap cleanup EXIT; cleanup
docker run -d --name cp02-pg --network host -e POSTGRES_HOST_AUTH_METHOD=trust -e PGPORT="$PGPORT_" "postgres:$MAJOR" \
  -c shared_buffers=128MB -c work_mem=4MB -c listen_addresses=127.0.0.1 >/dev/null
U="postgresql://postgres@127.0.0.1:$PGPORT_/postgres"
for _ in $(seq 40); do psql "$U" -Atc "select 1" >/dev/null 2>&1 && break; sleep 1; done
P=(psql "$U" -X -q -v ON_ERROR_STOP=1)
"${P[@]}" -f "$ROOT/tests/db/00_supabase_shim.sql" >/dev/null
for f in "$ROOT"/supabase/migrations/*.sql; do "${P[@]}" -f "$f" >/dev/null; done
"${P[@]}" -f "$B/seed.sql"
"${P[@]}" -c "create role authenticator login noinherit; grant anon, authenticated to authenticator;"
SECRET="$(head -c 32 /dev/urandom | base64 | tr -d '=+/')"
docker run -d --name cp02-pgrst --network host -e PGRST_DB_URI="postgres://authenticator@127.0.0.1:$PGPORT_/postgres" -e PGRST_DB_SCHEMAS=public \
  -e PGRST_DB_ANON_ROLE=anon -e PGRST_JWT_SECRET="$SECRET" -e PGRST_SERVER_HOST=127.0.0.1 -e PGRST_SERVER_PORT="$API" postgrest/postgrest:v12.2.12 >/dev/null
SECRET="$SECRET" python3 -I - "$OUT/jwt" <<'PY'
import base64, hashlib, hmac, json, os, sys, time
b = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=")
h = b(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
p = b(json.dumps({"role": "authenticated", "sub": "7c000000-0000-0000-0000-0000000000a1", "exp": int(time.time()) + 7200}).encode())
open(sys.argv[1], "w").write((h + b"." + p + b"." + b(hmac.new(os.environ["SECRET"].encode(), h + b"." + p, hashlib.sha256).digest())).decode())
PY
for _ in $(seq 30); do curl -sf -o /dev/null -H "Authorization: Bearer $(cat "$OUT/jwt")" "http://127.0.0.1:$API/sports_news_items?limit=1" && break; sleep 1; done
"${P[@]}" -At -c "select 'env', version(), current_setting('shared_buffers'), current_setting('work_mem'), (select count(*) from public.sports_news_items), pg_size_pretty(pg_relation_size('public.sports_news_items')), pg_size_pretty(pg_total_relation_size('public.sports_news_items'))" > "$OUT/env.txt"
python3 -I "$B/bench-http.py" "http://127.0.0.1:$API" "$OUT/jwt" "pg$MAJOR-postgrest-before" > "$OUT/http-pg$MAJOR-before.json"
"${P[@]}" -f "$B/proposal-min.sql"
"${P[@]}" -At -c "select 'index', pg_size_pretty(pg_relation_size('public.sports_news_items_project_score')), (select pg_size_pretty(pg_relation_size('public.sports_news_items_project_recent')))" >> "$OUT/env.txt"
python3 -I "$B/bench-http.py" "http://127.0.0.1:$API" "$OUT/jwt" "pg$MAJOR-postgrest-with-index" > "$OUT/http-pg$MAJOR-after.json"
rm -f "$OUT/jwt"
