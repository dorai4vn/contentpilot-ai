// CP10 Stage B: pure, DB-free helpers (guard, topology, caps, clock, accounting). No network, no secrets, no product code.
export const ACK = "I-ACK-CP10-DISPOSABLE-PG17";
export const PRODUCT_FN12_MAX = 120; // supabase/migrations/20261217090000_cp08_phase1_schema.sql:136 (check 0..120) - read back, never lifted
export const HUB_FIXTURE_SIZE = 30; // fixture convention only (not a product cap; real cap 1000 channels/HUB, 50 HUB/workspace)
export const BULK_MAX = 50; // cp08_approve_bulk accepts 1..50 items
export const JOB_TIMEOUT_MIN = 45;
export const CLOCK_MARGIN_MIN = 15;
export const MIDNIGHT_GUARD_MIN = 60;
export const SCALES = [1, 10, 90, 250, 500];

export const BASE_SHA = "33154257f124b8b65d953808b29058f0f93628c1"; // trusted main the expectations below were read from
const AUTH = "authenticated"; // revoke all from public/anon/authenticated/service_role then grant execute to authenticated
const PRIV = "private"; // revoked from all four, owner-only (contentpilot_private)
// Expected installed identity (pg_get_function_identity_arguments / pg_get_function_result), security definer, search_path='' and ACL class, from the migrations on main 33154257.
export const RPCS = {
  "public.cp08_request_approval": { args: "p_variant_id uuid, p_revision integer", ret: "jsonb", acl: AUTH },
  "public.cp08_approve": { args: "p_approval_id uuid, p_revision integer, p_channel_id uuid, p_snapshot_id uuid, p_content_sha256 text", ret: "jsonb", acl: AUTH },
  "public.cp08_approve_bulk": { args: "p_items jsonb", ret: "jsonb", acl: AUTH },
  "public.pq_release": { args: "p_delivery_id uuid", ret: "jsonb", acl: AUTH },
  "public.pq_claim_deliveries": { args: "p_workspace_id uuid, p_limit integer", ret: "jsonb", acl: AUTH },
  "public.pq_begin_send": { args: "p_delivery_id uuid, p_lease_token uuid, p_fence bigint", ret: "jsonb", acl: AUTH },
  "public.cp08_precall_check": { args: "p_delivery_id uuid, p_lease_token uuid, p_fence bigint", ret: "text", acl: AUTH },
  "public.pq_finish_delivery": { args: "p_delivery_id uuid, p_lease_token uuid, p_fence bigint, p_outcome text, p_external_id text DEFAULT NULL::text, p_error_code text DEFAULT NULL::text, p_retry_after_s integer DEFAULT NULL::integer", ret: "jsonb", acl: AUTH },
  "public.set_sports_automation_mode": { args: "p_workspace_id uuid, p_project_id uuid, p_destination_id uuid, p_mode text, p_daily_quota integer, p_scan_interval_hours integer DEFAULT NULL::integer, p_posts_per_scan integer DEFAULT NULL::integer", ret: "integer", acl: AUTH },
  "contentpilot_private.cp08_quota_reserve": { args: "p_delivery_id uuid, p_attempt_no integer", ret: "jsonb", acl: PRIV },
};
export const TRIGGER_KEY = "trigger:public.social_channels.social_channels_enabled_guard";
export const FP_KEYS = [...Object.keys(RPCS), TRIGGER_KEY];

/** Verdict for ONE function from the json_agg rows of the catalog query. Fails closed: 0 rows = missing, >1 = overloaded. Returns [] when OK. */
export function rpcProblems(fn, rows) {
  const spec = RPCS[fn];
  if (!spec) return ["unknown_fn"];
  if (!Array.isArray(rows) || rows.length === 0) return ["missing"];
  if (rows.length > 1) return ["overloaded"];
  const r = rows[0];
  const bad = [];
  if (r.args !== spec.args) bad.push("args");
  if (r.ret !== spec.ret) bad.push("return_type");
  if (r.secdef !== true) bad.push("not_security_definer");
  if (!Array.isArray(r.cfg) || !r.cfg.includes('search_path=""')) bad.push("search_path");
  const want = spec.acl === AUTH ? { pub: false, anon: false, authenticated: true, service_role: false } : { pub: false, anon: false, authenticated: false, service_role: false };
  for (const k of Object.keys(want)) if (r[k] !== want[k]) bad.push(`acl_${k}`); // null (role missing) also fails
  return bad;
}

/** pg_get_constraintdef of cp08_channel_automation daily_quota check; migration 20261217090000:136 'between 0 and 120' is stored as >= 0 AND <= 120. */
export const quotaCheckOk = (def) => /daily_quota\s*>=\s*0\b.*daily_quota\s*<=\s*120\b/.test(String(def));
/** hubs_workspace_project_key unique columns, in order (migration 20261206090000:38). */
export const HUB_UNIQUE_COLS = "workspace_id,project_id";

/** Baseline envelope {schema:1, base, fp:{key:value}}: exact key set, string values, pinned base; anything else is invalid. Returns the fp object or throws. */
export function validateBaseline(b) {
  const bad = (m) => { throw new Error(`baseline_invalid:${m}`); };
  if (!b || typeof b !== "object" || Array.isArray(b)) bad("not_object");
  if (Object.keys(b).sort().join() !== "base,fp,schema") bad("envelope_keys");
  if (b.schema !== 1) bad("schema");
  if (b.base !== BASE_SHA) bad("base_mismatch");
  if (!b.fp || typeof b.fp !== "object" || Array.isArray(b.fp)) bad("fp_not_object");
  for (const k of Object.keys(b.fp)) if (!FP_KEYS.includes(k)) bad(`unknown_key:${k}`);
  for (const k of FP_KEYS) {
    if (!(k in b.fp)) bad(`missing_key:${k}`);
    if (typeof b.fp[k] !== "string" || !b.fp[k] || b.fp[k] === "missing") bad(`bad_value:${k}`);
  }
  return b.fp;
}
export const makeBaseline = (fp) => { validateBaseline({ schema: 1, base: BASE_SHA, fp }); return JSON.stringify({ schema: 1, base: BASE_SHA, fp }, null, 1) + "\n"; };

/** n channels -> channels per HUB (30/HUB, remainder last): 250 = 8x30+10, 500 = 16x30+20. */
export function topology(n) {
  if (!SCALES.includes(n)) throw new Error(`scale_not_allowed:${n}`);
  const hubs = Array(Math.floor(n / HUB_FIXTURE_SIZE)).fill(HUB_FIXTURE_SIZE);
  if (n % HUB_FIXTURE_SIZE) hubs.push(n % HUB_FIXTURE_SIZE);
  return hubs;
}

/** Expected caps per HUB (distinct project each): channel daily=1; HUB/platform/FN12 = channel count (1..30); legacy claims 0. */
export function capPlan(n) {
  return topology(n).map((c, i) => {
    if (c < 1 || c > HUB_FIXTURE_SIZE || c > PRODUCT_FN12_MAX) throw new Error("cap_out_of_range");
    return { hub: i, channels: c, channelDaily: 1, hubCap: c, platformCap: c, fn12Daily: c, legacyClaims: 0 };
  });
}

export function compareReadback(planned, actual) {
  const bad = [];
  for (const k of Object.keys(planned)) if (planned[k] !== actual?.[k]) bad.push(`${k}:${planned[k]}!=${actual?.[k]}`);
  if (bad.length) throw new Error(`readback_mismatch:${bad.join(",")}`);
  return true;
}

/** DB target: explicit, loopback/socket, cp10_ prefix, operator ACK. Arbitrary PG-prefixed or URL variables are rejected, never forwarded. */
const FORBIDDEN_ENV = [/^DATABASE_URL$/, /^TEST_DATABASE_URL$/, /^POSTGRES_/, /^SUPABASE_/, /^PG(?!CONNECT_TIMEOUT$)/];
export function resolveTarget(env) {
  const bad = Object.keys(env).filter((k) => env[k] && FORBIDDEN_ENV.some((r) => r.test(k)));
  if (bad.length) throw new Error(`forbidden_env:${bad.join(",")}`);
  if (env.CP10_ACK !== ACK) throw new Error("ack_missing");
  const host = env.CP10_DB_HOST ?? "";
  const loopback = ["127.0.0.1", "localhost", "::1"].includes(host) || /^\/[\w./-]+$/.test(host) && !host.includes("..");
  if (!loopback) throw new Error("host_not_loopback");
  const db = env.CP10_DB_NAME ?? "";
  if (!/^cp10_[a-z0-9_]{1,40}$/.test(db)) throw new Error("db_prefix_not_cp10");
  const port = Number(env.CP10_DB_PORT ?? "5432");
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("bad_port");
  const user = env.CP10_DB_USER ?? "postgres";
  if (!/^[a-z_][a-z0-9_]{0,30}$/.test(user)) throw new Error("bad_user");
  return { host, port: String(port), db, user, transport: host.startsWith("/") ? "socket" : "tcp" };
}

/** Dubai clock window: refuse within 60 min either side of midnight and when remaining time <= 45 + 15 min. minutes = minutes since Dubai 00:00. */
export function clockWindow(minutes) {
  if (!Number.isInteger(minutes) || minutes < 0 || minutes >= 1440) throw new Error("bad_minutes");
  const remaining = 1440 - minutes;
  if (minutes < MIDNIGHT_GUARD_MIN || remaining < MIDNIGHT_GUARD_MIN) return { ok: false, reason: "midnight_guard", remaining };
  if (remaining <= JOB_TIMEOUT_MIN + CLOCK_MARGIN_MIN) return { ok: false, reason: "insufficient_remaining", remaining };
  return { ok: true, remaining };
}

/** Server-reported `result:reason` label of one bulk item. */
const label = (i) => `${i?.result}${i?.reason ? `:${i.reason}` : ""}`;
/**
 * Per-item bulk accounting against the real cp08_approve_bulk contract (migration 20261218090000:125): top-level 'done' proves nothing;
 * response has exactly one item per input item, ordered by (variant_id, approval_id) NOT input order; a null/duplicate approval_id yields
 * {approval_id, result:'refused', reason:'invalid_item'} (first occurrence is processed normally). expected = one entry per INPUT item:
 * [{approval_id|null, result:'approved'|'refused', reason?}] (a duplicate's later occurrences are expected as refused/invalid_item). Multiset per id.
 */
export function accountBulk(resp, expected) {
  if (resp?.result !== "done" || !Array.isArray(resp.items)) throw new Error("bulk_shape");
  if (resp.items.some((i) => !i || typeof i !== "object" || !["approved", "refused"].includes(i.result))) throw new Error("bulk_shape");
  const group = (arr) => arr.reduce((m, [id, l]) => m.set(String(id), [...(m.get(String(id)) ?? []), l].sort()), new Map());
  const got = group(resp.items.map((i) => [i.approval_id ?? null, label(i)]));
  const want = group(expected.map((e) => [e.approval_id ?? null, label(e)]));
  const tally = { approved: 0, refused: 0, reasons: {}, unexpected: [] };
  for (const i of resp.items) {
    if (i.result === "approved") tally.approved++;
    else { tally.refused++; const r = i.reason ?? "none"; tally.reasons[r] = (tally.reasons[r] ?? 0) + 1; }
  }
  for (const id of new Set([...got.keys(), ...want.keys()])) {
    const g = (got.get(id) ?? []).join("|"), w = (want.get(id) ?? []).join("|");
    if (g !== w) tally.unexpected.push({ approval_id: id, want: w || "absent", got: g || "missing" }); // unknown, missing and duplicate-count drift all land here
  }
  if (resp.items.length !== expected.length) tally.unexpected.push({ want: `${expected.length} items`, got: `${resp.items.length}` });
  return tally;
}
export function chunks(arr, size = BULK_MAX) {
  if (!Number.isInteger(size) || size < 1 || size > BULK_MAX) throw new Error("chunk_size");
  const out = [];
  for (let i = 0; i < arr.length; i += size) out.push(arr.slice(i, i + size));
  return out;
}

export function fingerprintDiff(baseline, current) {
  const keys = new Set([...Object.keys(baseline), ...Object.keys(current)]);
  return [...keys].filter((k) => baseline[k] !== current[k]);
}

export const redact = (s) => String(s).replace(/(postgres(?:ql)?:\/\/)[^\s'"]+/gi, "$1[redacted]").replace(/(password|token|secret|key)\s*[=:]\s*\S+/gi, "$1=[redacted]").replace(/\b(bearer\s+)[\w.~+/=-]+/gi, "$1[redacted]").replace(/\beyJ[\w-]{8,}\.[\w.-]+/g, "[redacted-jwt]");
