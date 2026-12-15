# PG17 CI benchmark provenance

- Repository head: `f581ee4d7fe655c1e1f9f32ea2dd92d11a86f696` (draft PR #124)
- CI run: 49610165229, DB job: 152776970840 (job log, step running `scripts/test-db.sh`)
- Server: PostgreSQL 17.12 (Debian 17.12-1.pgdg13+1), `CP06_REQUIRE_PG=1`
- `bench_result.jsonl`: the 13 `BENCH_RESULT {json}` log lines, one JSON object per line, in log order (12 matrix: channels 1/10/90 x workers 1/2/4/8, then 1 recovery run). Only the log timestamp and the `BENCH_RESULT ` tag were removed.
- Extracted with: `grep -o 'BENCH_RESULT {.*' job.log | sed 's/^BENCH_RESULT //'`
- Not PG18. The PG18.7 local run lives in `../raw-pg18-local/` and is a different data set.
- Mock only: no network, no provider, no production data.
