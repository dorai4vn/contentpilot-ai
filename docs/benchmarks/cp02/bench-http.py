"""CP02 v3: times the REAL PostgREST HTTP requests that listNewsroom() issues (page query, then the batch queries in
parallel with the page's literal ids), on a DISPOSABLE stack (Postgres + PostgREST in local containers, random JWT secret).
Usage: bench-http.py POSTGREST_URL JWT_FILE [label]   -> JSON on stdout.  20 measured warm runs after 3 warm-ups.
`page_ms` = the page query alone; `flow_ms` = page + parallel batches (what the server component waits for)."""
import http.client, json, statistics, sys, time, urllib.parse
from concurrent.futures import ThreadPoolExecutor

base, jwt_file = urllib.parse.urlparse(sys.argv[1]), sys.argv[2]
label = sys.argv[3] if len(sys.argv) > 3 else ""
JWT = open(jwt_file).read().strip()
WS, P1 = "7c000000-0000-0000-0000-000000000001", "7c100000-0000-0000-0000-000000000001"
COLS = "source_url,project_id,score,has_image,assessment,created_at,post_id,event_key"
NEWEST = "created_at.desc,project_id.desc,source_url.desc"
SCORE = "score.desc,created_at.desc,project_id.desc,source_url.desc"
q = urllib.parse.quote

def page(order, extra="", offset=0, select=COLS):
    return f"/sports_news_items?select={q(select, safe=',()!:*')}&workspace_id=eq.{WS}&project_id=eq.{P1}{extra}&order={order}&limit=26&offset={offset}"

EMB_REQ = ",content_posts!inner(content_publish_requests!inner(status,expires_at))"
EMB_DEL = ",content_posts!inner(publish_deliveries!inner(status))"
SC = {
 "page1_newest": page(NEWEST),
 "deep_offset_4975": page(NEWEST, offset=4975),
 "filter_score_7_9": page(NEWEST, "&score=gte.7&score=lte.9"),
 "filter_date_1day_dubai": page(NEWEST, "&created_at=gte." + q("2026-12-01T00:00:00+00:00") + "&created_at=lt." + q("2026-12-02T00:00:00+00:00")),
 "filter_source_tuoitre": page(NEWEST, "&source_url=like." + q("https://tuoitre.vn/%")),
 "search_title_ilike": page(NEWEST, "&or=" + q("(assessment->>title.ilike.*Nam Định*,source_url.ilike.*Nam Định*)")),
 "sort_score_page1": page(SCORE),
 "sort_score_deep_offset_1000": page(SCORE, offset=1000),
 "filter_status_pending": page(NEWEST, "&content_posts.content_publish_requests.status=eq.pending&content_posts.content_publish_requests.expires_at=gt." + q("2026-11-01T00:00:00Z"), select=COLS + EMB_REQ),
 "filter_status_sent": page(NEWEST, "&content_posts.publish_deliveries.status=eq.succeeded", select=COLS + EMB_DEL),
}

def conn(): return http.client.HTTPConnection(base.hostname, base.port)
def get(c, path):
    c.request("GET", path, headers={"Authorization": "Bearer " + JWT})
    r = c.getresponse(); body = r.read()
    if r.status != 200: sys.exit(f"HTTP {r.status}: {body[:200]!r} for {path[:120]}")
    return json.loads(body), len(body)

def lit(vals): return "(" + ",".join(q(v, safe="") for v in vals) + ")"

def flow(c, path):
    t0 = time.perf_counter(); rows, nbytes = get(c, path); t1 = time.perf_counter()
    rows = rows[:25]
    ids = [r["post_id"] for r in rows if r.get("post_id")]
    keys = [r["event_key"] for r in rows if r.get("event_key")]
    urls = [r["source_url"] for r in rows]
    batches = []
    if ids:
        batches.append(f"/content_publish_requests?select=post_id,status,expires_at&workspace_id=eq.{WS}&post_id=in.{lit(ids)}&order=id&limit=501")
        batches.append(f"/publish_deliveries?select=post_id,status&workspace_id=eq.{WS}&post_id=in.{lit(ids)}&order=id&limit=501")
    cols = "id,source_url,decision,reasons,created_at,matched_event_key"
    if keys: batches.append(f"/sports_news_event_matches?select={cols}&workspace_id=eq.{WS}&matched_event_key=in.{lit(keys)}&order=created_at.desc,id&limit=201")
    batches.append(f"/sports_news_event_matches?select={cols}&workspace_id=eq.{WS}&source_url=in.{lit(urls)}&order=created_at.desc,id&limit=201")
    with ThreadPoolExecutor(len(batches)) as ex:
        sizes = list(ex.map(lambda b: get(conn(), b)[1], batches))
    t2 = time.perf_counter()
    return (t1 - t0) * 1000, (t2 - t0) * 1000, nbytes + sum(sizes), len(rows)

def stat(xs):
    s = sorted(xs); return {"median_ms": round(statistics.median(xs), 2), "p95_ms": round(s[max(0, int(len(s) * .95) - 1)], 2), "max_ms": round(max(xs), 2)}

out = {"label": label, "runs": 20, "warmup": 3, "scenarios": {}}
c = conn()
for name, path in SC.items():
    for _ in range(3): flow(c, path)
    pages, flows, nb, nrows = [], [], 0, 0
    for _ in range(20):
        a, b, nb, nrows = flow(c, path); pages.append(a); flows.append(b)
    out["scenarios"][name] = {"page": stat(pages), "flow": stat(flows), "response_bytes_per_flow": nb, "rows": nrows}
# thumbnail source reads (what /api/sports-news/thumb does): original (~24 KB here) for first-time render, flag only for 304 revalidation
pid = get(c, page(NEWEST, select="post_id,has_image") + "&has_image=eq.true")[0][0]["post_id"]
for name, sel in (("thumb_source_original", "image_base64"), ("thumb_revalidate_flag_only", "has_image")):
    path = f"/sports_news_items?select={sel}&post_id=eq.{pid}"
    for _ in range(3): get(c, path)
    xs, nb = [], 0
    for _ in range(20):
        t = time.perf_counter(); _, nb = get(c, path); xs.append((time.perf_counter() - t) * 1000)
    out["scenarios"][name] = {"page": stat(xs), "flow": stat(xs), "response_bytes_per_flow": nb, "rows": 1}
print(json.dumps(out, ensure_ascii=False, indent=1))
