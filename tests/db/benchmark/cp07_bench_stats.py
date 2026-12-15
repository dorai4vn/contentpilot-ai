"""CP07 design section 7 benchmark: metrics + invariants of ONE run from its raw TSV logs (stdlib only; run as python3 -I).
usage: cp07_bench_stats.py DIR C W N HUBS WALL_S ATT_TOTAL   -> one JSON object on stdout; "violations" lists every broken invariant.
Raw files in DIR (written by cp07_bench.sh): jobs.tsv, claims.tsv, final.tsv. Nothing here is invented: every number is computed from them."""
import json, sys

d, C, W, N, HUBS, WALL, ATT = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]), float(sys.argv[6]), int(sys.argv[7])
# bench-scaled token buckets (cp07_bench.sh sets exactly these): (capacity, refill/s)
BUCKETS = {"channel": (5, 10), "bot": (10, 20), "platform": (10, 12)}


def rows(name):
    with open(f"{d}/{name}") as f:
        return [l.rstrip("\n").split("\t") for l in f if l.strip()]


def pct(v, p):  # nearest-rank
    if not v:
        return None
    v = sorted(v)
    return round(v[max(0, -(-p * len(v) // 100) - 1)], 3)


def dist(v):
    return {"n": len(v), "p50": pct(v, 50), "p95": pct(v, 95), "p99": pct(v, 99)}


def jain(x):
    s = sum(x)
    return round(s * s / (len(x) * sum(i * i for i in x)), 4) if s else None


# jobs: did channel hub fence cls c0 c1 b1 f1 result   (times = epoch seconds; b1/f1 empty if that step never happened; result = ok|crash|abandon|ERR)
jobs = [dict(did=r[0], ch=r[1], hub=r[2], fence=int(r[3]), cls=r[4], c0=float(r[5]), c1=float(r[6]), b1=float(r[7]) if r[7] else None, f1=float(r[8]) if r[8] else None, res=r[9]) for r in rows("jobs.tsv")]
claims = [(float(r[0]), float(r[1]), int(r[2])) for r in rows("claims.tsv")]  # c0 c1 leases_returned
final = {r[0]: dict(state=r[1], attempts=int(r[2]), code=r[3], upd=float(r[4])) for r in rows("final.tsv")}
viol = []

# --- invariants ---------------------------------------------------------------------------------------------
dup = len(jobs) - len({(j["did"], j["fence"]) for j in jobs})
if dup:
    viol.append(f"duplicate claims: {dup}")
if len(final) != N:
    viol.append(f"rows in final.tsv {len(final)} != N {N}")
states = {}
for v in final.values():
    states[v["state"]] = states.get(v["state"], 0) + 1
retry_pending = sum(1 for v in final.values() if v["state"] == "queued" and v["attempts"] >= 1)
open_ = sum(1 for v in final.values() if v["state"] in ("held", "leased", "sending") or (v["state"] == "queued" and v["attempts"] == 0))
if open_:
    viol.append(f"{open_} deliveries neither settled nor waiting for a retry: {states}")
injected_unknown = sum(1 for j in jobs if j["fence"] == 1 and j["cls"] in ("http_5xx", "timeout", "crash_sending") and j["b1"] is not None)
if states.get("outcome_unknown", 0) != injected_unknown:
    viol.append(f"outcome_unknown {states.get('outcome_unknown', 0)} != injected {injected_unknown}")
calls = {}
for j in jobs:
    if j["b1"] is not None:
        calls[j["did"]] = calls.get(j["did"], 0) + 1
resend = sum(1 for k, v in final.items() if v["state"] == "outcome_unknown" and (calls.get(k, 0) != 1 or v["attempts"] != 1))
if resend:
    viol.append(f"{resend} resends after outcome_unknown")
mock_calls = sum(calls.values())
if mock_calls != ATT:
    viol.append(f"mock calls {mock_calls} != attempts rows {ATT}")
errs = sum(1 for j in jobs if j["res"] == "ERR")
if errs:
    viol.append(f"{errs} worker RPC errors")

# bucket: definite violations only. A debit happened somewhere in [c0, c1] of its claim call; the bucket starts full, so n consecutive leases i..j of one scope
# need n <= capacity + refill * (debit_j - debit_i), and debit_j - debit_i <= c1_j - c0_i. Reported only if even the most favourable placement breaks it.
def bucket_viol(ev, cap, rate):
    ev = sorted(ev, key=lambda e: e[1])
    bad = 0
    for j in range(len(ev)):
        if any((j - i + 1) > cap + rate * (ev[j][1] - ev[i][0]) + 1e-3 for i in range(j + 1)):
            bad += 1
    return bad
first = [j for j in jobs if j["fence"] >= 1]
bv = {"platform": bucket_viol([(j["c0"], j["c1"]) for j in first], *BUCKETS["platform"])}
chs = {}
for j in first:
    chs.setdefault(j["ch"], []).append((j["c0"], j["c1"]))
bv["channel"] = sum(bucket_viol(e, *BUCKETS["channel"]) for e in chs.values())
bv["bot"] = sum(bucket_viol(e, *BUCKETS["bot"]) for e in chs.values())
if sum(bv.values()):
    viol.append(f"bucket violations {bv}")

# --- metrics ------------------------------------------------------------------------------------------------
lease_claims = [(c0, c1) for c0, c1, n in claims if n > 0]
cl_all = [(c1 - c0) * 1000 for c0, c1, n in claims]
cl_lease = [(c1 - c0) * 1000 for c0, c1, n in claims if n > 0]
c2f = [(j["f1"] - j["c1"]) * 1000 for j in jobs if j["f1"] is not None]
sent = states.get("sent", 0)
completed = sum(1 for j in jobs if j["f1"] is not None)
# fairness: demand is equal per channel/HUB; window = the first min(C, leases) first-time leases by claim end. Ideal round robin gives every channel one lease.
fl = sorted((j for j in jobs if j["fence"] == 1), key=lambda j: j["c1"])[: min(C, N)]
chan_all = sorted({j["ch"] for j in jobs})
xs = [sum(1 for j in fl if j["ch"] == c) for c in chan_all] + [0] * (C - len(chan_all))
hub_all = sorted({j["hub"] for j in jobs})
xh = [sum(1 for j in fl if j["hub"] == h) for h in hub_all] + [0] * (HUBS - len(hub_all))
# recovery
crash_rec = [v["upd"] - j["b1"] for j in jobs if j["cls"] == "crash_sending" and j["fence"] == 1 and j["b1"] is not None for v in [final[j["did"]]] if v["state"] == "outcome_unknown"]
lease1 = {j["did"]: j["c1"] for j in jobs if j["fence"] == 1}
abandoned = {j["did"] for j in jobs if j["cls"] == "abandon_leased"}
relet = {}
for j in sorted(jobs, key=lambda j: j["c1"]):
    if j["fence"] > 1 and j["did"] in abandoned:
        relet.setdefault(j["did"], j["c1"])  # first re-lease (the expiry sweep also bumps the fence, so it is not exactly 2)
aband_rec = [t - lease1[k] for k, t in relet.items() if k in lease1]
print(json.dumps({
    "channels": C, "workers": W, "jobs": N, "wall_s": round(WALL, 3),
    "final_states": states, "retry_pending": retry_pending,
    "throughput_jobs_per_s": round(completed / WALL, 3) if WALL > 0 else None, "throughput_basis": "jobs that went through begin_send (and, unless crashed, finish) / wall time of the whole run, incl. psql process spawn per RPC",
    "sent_per_s": round(sent / WALL, 3) if WALL > 0 else None,
    "claim_rpc_ms_all_calls": dist(cl_all), "claim_rpc_ms_calls_that_leased": dist(cl_lease), "claim_to_finish_ms": dist(c2f),
    "jain_channels": jain(xs), "jain_hubs": jain(xh), "fairness_window_leases": len(fl),
    "duplicate_claims": dup, "bucket_violations": bv, "mock_calls": mock_calls, "attempt_rows": ATT,
    "injected": {k: sum(1 for j in jobs if j["fence"] == 1 and j["cls"] == k and j["b1"] is not None) for k in ("ok", "rate_limited_429", "http_5xx", "timeout", "crash_sending")}
                | {"abandon_leased": sum(1 for j in jobs if j["cls"] == "abandon_leased")},
    "outcome_unknown": states.get("outcome_unknown", 0), "injected_unknown_class": injected_unknown, "resend_after_outcome_unknown": resend,
    "recovery_crash_sending_to_outcome_unknown_s": {"n": len(crash_rec), "p50": pct(crash_rec, 50), "max": round(max(crash_rec), 3) if crash_rec else None},
    "recovery_abandoned_lease_to_relased_s": {"n": len(aband_rec), "p50": pct(aband_rec, 50), "max": round(max(aband_rec), 3) if aband_rec else None},
    "violations": viol,
}))
