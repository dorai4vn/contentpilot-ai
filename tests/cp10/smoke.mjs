#!/usr/bin/env node
// CP10 Stage C1 smoke: measured-path contract (1 Auto + 1 Semi, real RPCs, no-network mock). NO DB driver, NO network module, NO SQL here.
// Fixture provisioning + the PG17 run are NOT implemented/UNRUN (docs/architecture/CP10_DESIGN.md Stage C). CLI = guard only, exit 2 UNRUN.
import { clockWindow, redact, resolveTarget } from "./lib.mjs";

const MGR = "manager", WRK = "worker";
const REQ = [["cp08_request_approval", MGR], ["cp08_approve", MGR]];
const TAIL = [["pq_release", MGR], ["pq_claim_deliveries", WRK], ["pq_begin_send", WRK], ["cp08_precall_check", WRK], ["MOCK", WRK], ["pq_finish_delivery", WRK]];
/** Measured path per mode. Semi = approval first; Auto = no approval row (route/config from cp08_set_channel_automation). enqueue is worker-run (can_run_delivery_worker). */
export const MEASURED_PATH = { semi: [["pq_enqueue_delivery", WRK], ...REQ, ...TAIL], auto: [["pq_enqueue_delivery", WRK], ...TAIL] };
export const ALLOWED_RPC = new Set(Object.values(MEASURED_PATH).flat().map(([n]) => n));

/** Validate a recorded trace [{step, role, committed?}] against the mode path. Returns [] when PASS, else problem codes. MOCK needs a committed precall that returned the allow value. */
export function traceProblems(mode, trace) {
  const want = MEASURED_PATH[mode];
  if (!want) return ["unknown_mode"];
  const p = [];
  if (trace.length !== want.length) p.push("step_count");
  want.forEach(([n, r], i) => { const t = trace[i]; if (!t || t.step !== n) p.push(`order:${i}:${n}`); else if (t.role !== r) p.push(`role:${n}`); });
  const pre = trace.findIndex((t) => t.step === "cp08_precall_check"), mock = trace.findIndex((t) => t.step === "MOCK");
  if (mock >= 0 && (pre < 0 || pre > mock || trace[pre].committed !== true)) p.push("mock_before_committed_precall");
  if (trace.filter((t) => t.step === "MOCK").length > 1) p.push("duplicate_mock_call");
  for (const t of trace) if (t.step !== "MOCK" && !ALLOWED_RPC.has(t.step)) p.push(`non_rpc_step:${t.step}`);
  return p;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const end = (c, m) => { console.log(redact(m)); process.exit(c); };
  let t;
  try { t = resolveTarget(process.env); } catch (e) { end(2, `UNRUN refused target: ${e.message}`); }
  const d = new Date(), dubai = new Date(d.getTime() + 4 * 3600e3);
  const w = clockWindow(dubai.getUTCHours() * 60 + dubai.getUTCMinutes());
  if (!w.ok) end(2, `UNRUN clock window: ${w.reason}`);
  end(2, `UNRUN fixtures+PG17 smoke not implemented (target ${t.db} accepted by guard only)`);
}
