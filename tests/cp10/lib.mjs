// CP10 Stage B: pure, DB-free helpers (guard, topology, caps, clock, accounting). No network, no secrets, no product code.
export const ACK = "I-ACK-CP10-DISPOSABLE-PG17";
export const PRODUCT_FN12_MAX = 120; // supabase/migrations/20261217090000_cp08_phase1_schema.sql:136 (check 0..120) - read back, never lifted
export const HUB_FIXTURE_SIZE = 30; // fixture convention only (not a product cap; real cap 1000 channels/HUB, 50 HUB/workspace)
export const BULK_MAX = 50; // cp08_approve_bulk accepts 1..50 items
export const JOB_TIMEOUT_MIN = 45;
export const CLOCK_MARGIN_MIN = 15;
export const MIDNIGHT_GUARD_MIN = 60;
export const SCALES = [1, 10, 90, 250, 500];

// Expected installed signatures (identity args as pg_get_function_identity_arguments prints them), from the migrations on main 33154257.
export const RPCS = {
  "public.cp08_request_approval": "p_variant_id uuid, p_revision integer",
  "public.cp08_approve": "p_approval_id uuid, p_revision integer, p_channel_id uuid, p_snapshot_id uuid, p_content_sha256 text",
  "public.cp08_approve_bulk": "p_items jsonb",
  "public.pq_release": "p_delivery_id uuid",
  "public.pq_claim_deliveries": "p_workspace_id uuid, p_limit integer",
  "public.pq_begin_send": "p_delivery_id uuid, p_lease_token uuid, p_fence bigint",
  "public.cp08_precall_check": "p_delivery_id uuid, p_lease_token uuid, p_fence bigint",
  "public.pq_finish_delivery": "p_delivery_id uuid, p_lease_token uuid, p_fence bigint, p_outcome text, p_external_id text, p_error_code text, p_retry_after_s integer",
  "public.set_sports_automation_mode": "p_workspace_id uuid, p_project_id uuid, p_destination_id uuid, p_mode text, p_daily_quota integer, p_scan_interval_hours integer, p_posts_per_scan integer",
  "contentpilot_private.cp08_quota_reserve": "p_delivery_id uuid, p_attempt_no integer",
};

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
  const loopback = ["127.0.0.1", "localhost", "::1"].includes(host) || /^\/[\w./-]+$/.test(host);
  if (!loopback) throw new Error("host_not_loopback");
  const db = env.CP10_DB_NAME ?? "";
  if (!/^cp10_[a-z0-9_]{1,40}$/.test(db)) throw new Error("db_prefix_not_cp10");
  const port = Number(env.CP10_DB_PORT ?? "5432");
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("bad_port");
  const user = env.CP10_DB_USER ?? "postgres";
  if (!/^[a-z_][a-z0-9_]{0,30}$/.test(user)) throw new Error("bad_user");
  return { host, port: String(port), db, user };
}

/** Dubai clock window: refuse within 60 min either side of midnight and when remaining time <= 45 + 15 min. minutes = minutes since Dubai 00:00. */
export function clockWindow(minutes) {
  if (!Number.isFinite(minutes) || minutes < 0 || minutes >= 1440) throw new Error("bad_minutes");
  const remaining = 1440 - minutes;
  if (minutes < MIDNIGHT_GUARD_MIN || remaining < MIDNIGHT_GUARD_MIN) return { ok: false, reason: "midnight_guard", remaining };
  if (remaining <= JOB_TIMEOUT_MIN + CLOCK_MARGIN_MIN) return { ok: false, reason: "insufficient_remaining", remaining };
  return { ok: true, remaining };
}

/** Per-item bulk accounting; top-level 'done' proves nothing. expected = [{approval_id, result, reason?}] in any order. */
export function accountBulk(resp, expected) {
  if (resp?.result !== "done" || !Array.isArray(resp.items)) throw new Error("bulk_shape");
  const by = new Map(resp.items.map((i) => [i.approval_id, i]));
  const tally = { approved: 0, refused: 0, reasons: {}, unexpected: [] };
  for (const e of expected) {
    const got = by.get(e.approval_id);
    const okRes = got && got.result === e.result && (e.reason === undefined || got.reason === e.reason);
    if (!okRes) tally.unexpected.push({ approval_id: e.approval_id, want: e.result + (e.reason ? `:${e.reason}` : ""), got: got ? got.result + (got.reason ? `:${got.reason}` : "") : "missing" });
    if (got?.result === "refused") { tally.refused++; tally.reasons[got.reason] = (tally.reasons[got.reason] ?? 0) + 1; }
    else if (got?.result === "approved") tally.approved++;
  }
  if (resp.items.length !== expected.length) tally.unexpected.push({ want: `${expected.length} items`, got: `${resp.items.length}` });
  return tally;
}
export function chunks(arr, size = BULK_MAX) {
  if (size < 1 || size > BULK_MAX) throw new Error("chunk_size");
  const out = [];
  for (let i = 0; i < arr.length; i += size) out.push(arr.slice(i, i + size));
  return out;
}

export function fingerprintDiff(baseline, current) {
  const keys = new Set([...Object.keys(baseline), ...Object.keys(current)]);
  return [...keys].filter((k) => baseline[k] !== current[k]);
}

export const redact = (s) => String(s).replace(/(postgres(?:ql)?:\/\/)[^\s'"]+/gi, "$1[redacted]").replace(/(password|token|secret|key)\s*[=:]\s*\S+/gi, "$1=[redacted]");
