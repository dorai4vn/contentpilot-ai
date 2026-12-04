"""Times Newsroom SQL (EXPLAIN ANALYZE) as role `authenticated` (RLS applies) on a disposable DB. Usage: bench.py URL proposal.sql"""
import json, statistics, subprocess, sys

url, proposal = sys.argv[1], sys.argv[2]
WS = "7c000000-0000-0000-0000-000000000001"
USER = "7c000000-0000-0000-0000-0000000000a1"
COLS = "source_url,project_id,score,has_image,assessment,created_at,post_id,event_key"
ORDER = "order by created_at desc, project_id desc, source_url desc"
P1 = "7c100000-0000-0000-0000-000000000001"
SCOPE = sys.argv[3] if len(sys.argv) > 3 else "workspace"  # "workspace" (v1) or "project" (v2: listNewsroom also filters project_id)
BASE = f"from public.sports_news_items n where n.workspace_id = '{WS}'" + (f" and n.project_id = '{P1}'" if SCOPE == "project" else "")
Q = {
 "page1_newest": f"select {COLS} {BASE} {ORDER} limit 26",
 "deep_offset_4975": f"select {COLS} {BASE} {ORDER} limit 26 offset 4975",
 "filter_score_7_9": f"select {COLS} {BASE} and score >= 7 and score <= 9 {ORDER} limit 26",
 "filter_date_1day_dubai": f"select {COLS} {BASE} and created_at >= now() - interval '3 days' and created_at < now() - interval '2 days' {ORDER} limit 26",
 "filter_source_tuoitre": f"select {COLS} {BASE} and source_url like 'https://tuoitre.vn/%' {ORDER} limit 26",
 "search_title_ilike": f"select {COLS} {BASE} and (assessment->>'title' ilike '%Nam Định%' or source_url ilike '%Nam Định%') {ORDER} limit 26",
 "sort_score_page1": f"select {COLS} {BASE} order by score desc, created_at desc, project_id desc, source_url desc limit 26",
 "filter_status_pending": f"select {COLS} {BASE} and exists (select 1 from public.content_posts p join public.content_publish_requests r on r.post_id = p.id where p.workspace_id = n.workspace_id and p.id = n.post_id and r.status = 'pending' and r.expires_at > now()) {ORDER} limit 26",
 "filter_status_sent": f"select {COLS} {BASE} and exists (select 1 from public.content_posts p join public.publish_deliveries d on d.post_id = p.id where p.workspace_id = n.workspace_id and p.id = n.post_id and d.status = 'succeeded') {ORDER} limit 26",
}
# v3: LITERAL ids/keys/urls of the real first page (v1/v2 used subqueries over sports_news_items under RLS, which added ~40 ms of unrelated cost).
def _lit(col, where=""):
    out = subprocess.run(["psql", url, "-X", "-q", "-At", "-c", f"select {col} from public.sports_news_items where workspace_id='{WS}' and project_id='{P1}' {where} order by created_at desc, project_id desc, source_url desc limit 25"], capture_output=True, text=True).stdout.split()
    return "array[" + ",".join("'" + v + "'" for v in out) + "]"
IDS = _lit("post_id", "and post_id is not null") + "::uuid[]"
KEYS = _lit("event_key", "and event_key is not null") + "::text[]"
URLS = _lit("source_url") + "::text[]"
BATCH = {
 "batch_requests_by_post": f"select post_id,status,expires_at from public.content_publish_requests where workspace_id='{WS}' and post_id = any({IDS}) limit 500",
 "batch_deliveries_by_post": f"select post_id,status from public.publish_deliveries where workspace_id='{WS}' and post_id = any({IDS}) limit 500",
 "batch_matches_by_event_key": f"select source_url,decision,reasons,created_at,matched_event_key from public.sports_news_event_matches where workspace_id='{WS}' and matched_event_key = any({KEYS}) order by created_at desc limit 200",
 "batch_matches_by_source_url": f"select source_url,decision,reasons,created_at,matched_event_key from public.sports_news_event_matches where workspace_id='{WS}' and source_url = any({URLS}) limit 200",
}
Q.update(BATCH)

def psql(sql):
    r = subprocess.run(["psql", url, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1", "-c", sql], capture_output=True, text=True)
    if r.returncode: sys.exit(r.stderr)
    return r.stdout

def explain(sql):
    out = psql(f"begin; set local role authenticated; select set_config('request.jwt.claim.sub','{USER}',true); explain (analyze, buffers, format json) {sql}; rollback;")
    plan = json.loads(out[out.index("\n[") + 1: out.rindex("]") + 1])[0]
    return plan["Execution Time"], plan["Plan"]

def nodes(p):
    yield p
    for c in p.get("Plans", []): yield from nodes(c)

def measure(name, sql, runs=20):
    for _ in range(3): explain(sql)  # warm-up
    times, plan = [], None
    for _ in range(runs):
        t, plan = explain(sql); times.append(t)
    s = sorted(times)
    scans = sorted({(n["Node Type"] + (" on " + n["Index Name"] if "Index Name" in n else "")) for n in nodes(plan) if "Scan" in n["Node Type"]})
    return {"query": name, "median_ms": round(statistics.median(times), 2), "p95_ms": round(s[int(len(s) * .95) - 1], 2), "max_ms": round(max(times), 2),
            "scans": scans, "shared_hit_blocks": plan.get("Shared Hit Blocks"), "shared_read_blocks": plan.get("Shared Read Blocks")}

result = {"rows_in_benchmark_workspace": int(psql(f"select count(*) from public.sports_news_items where workspace_id='{WS}'")),
          "postgres": psql("select version()").strip(), "runs_per_query": 20, "warmup_runs": 3}
result["list_query_selects_image_base64"] = "image_base64" in COLS
result["scope"] = SCOPE
result["current_indexes"] = [{n: measure(n, s)} for n, s in Q.items()]
psql(open(proposal).read())
result["with_proposed_indexes"] = [{n: measure(n, s)} for n, s in Q.items()]
print(json.dumps(result, ensure_ascii=False, indent=1))
