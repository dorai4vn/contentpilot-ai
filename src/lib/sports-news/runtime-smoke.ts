import "server-only";

import { createHash, randomUUID, timingSafeEqual } from "node:crypto";
import { readdirSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import sharp from "sharp";

import { IMAGE_MODEL_ID, IMAGE_MODEL_REVISION, IMAGE_POLICY_VERSION, localSigLipScorer, validateImageRelevance, type ImageScorer, type RelevanceVerdict } from "./image-relevance";

/**
 * FN11 FINAL QC-C: preview-only runtime smoke for the REAL local SigLIP path (loader, q8 model, /tmp cache, native
 * onnxruntime). Fixed workload (deterministic synthetic JPEG), no user inputs, no DB/worker/Telegram/OpenAI.
 * This module exists ONLY on the smoke branch; it must never be merged to main or deployed to Production.
 */

const instanceId = randomUUID().slice(0, 8);
const bootedAt = Date.now();
let requestCount = 0;
let modelLoadedHere = false;

/** Env var NAMES (never values) whose presence means the project is NOT isolated => refuse to run. */
const FORBIDDEN_ENV = /^(NEXT_PUBLIC_SUPABASE_|SUPABASE_|POSTGRES_|DATABASE_URL|OPENAI_|TELEGRAM_|CRON_SECRET|SPORTS_NEWS_|SERVICE_ROLE)/i;

export type SmokeGate = { ok: true } | { ok: false; status: number; error: string };
type Env = Record<string, string | undefined>;

export function smokeGate(env: Env, authorization: string | null): SmokeGate {
  if (env.FN11_SMOKE_ENABLE !== "1") return { ok: false, status: 404, error: "disabled" };
  if (env.VERCEL_ENV !== "preview") return { ok: false, status: 403, error: "preview_only" }; // rejects production, development and unset
  if (Object.keys(env).some((name) => FORBIDDEN_ENV.test(name) && env[name])) return { ok: false, status: 403, error: "env_not_isolated" };
  const token = env.FN11_SMOKE_TOKEN;
  if (!token || token.length < 16) return { ok: false, status: 403, error: "token_not_configured" };
  const digest = (value: string) => createHash("sha256").update(value).digest();
  if (!timingSafeEqual(digest(authorization ?? ""), digest(`Bearer ${token}`))) return { ok: false, status: 401, error: "unauthorized" };
  return { ok: true };
}

/** Deterministic 384x384 "pitch" (stripes + white lines). Synthetic: NOT a real football photo. */
export async function syntheticJpeg(): Promise<Buffer> {
  const size = 384;
  const raw = Buffer.alloc(size * size * 3);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const stripe = Math.floor(x / 48) % 2 === 0;
      const line = x === 192 || y === 40 || y === 344 || Math.abs(Math.hypot(x - 192, y - 192) - 50) < 1.5;
      const i = (y * size + x) * 3;
      raw[i] = line ? 245 : stripe ? 38 : 46;
      raw[i + 1] = line ? 245 : stripe ? 125 : 140;
      raw[i + 2] = line ? 245 : stripe ? 50 : 56;
    }
  }
  return sharp(raw, { raw: { width: size, height: size, channels: 3 } }).jpeg({ quality: 90 }).toBuffer();
}

function cacheState(dir: string) {
  let files = 0;
  let bytes = 0;
  const walk = (path: string, depth: number) => {
    if (depth > 6 || files > 2000) return;
    for (const name of readdirSync(path)) {
      const full = join(path, name);
      const stat = statSync(full);
      if (stat.isDirectory()) walk(full, depth + 1);
      else { files += 1; bytes += stat.size; }
    }
  };
  try { walk(dir, 0); return { dir, exists: true, files, mb: Math.round(bytes / 1e6) }; } catch { return { dir, exists: false, files: 0, mb: 0 }; }
}

function safeError(error: unknown) {
  const e = error as { name?: string; code?: unknown; message?: unknown };
  return {
    name: typeof e?.name === "string" ? e.name.slice(0, 60) : "Error",
    code: typeof e?.code === "string" ? e.code.slice(0, 60) : null, // e.g. ERR_DLOPEN_FAILED
    message: typeof e?.message === "string" ? e.message.slice(0, 240) : "",
  };
}

const rssMb = () => Math.round(process.memoryUsage().rss / 1e6);
const peakRssMb = () => Math.round(process.resourceUsage().maxRSS / 1e3); // KB -> MB (Linux)

export type SmokeDeps = { scorer?: ImageScorer; validate?: typeof validateImageRelevance; cacheDir?: string };

export async function runSigLipSmoke(deps: SmokeDeps = {}) {
  requestCount += 1;
  const scorer = deps.scorer ?? localSigLipScorer;
  const validate = deps.validate ?? validateImageRelevance;
  const cacheDir = deps.cacheDir ?? (process.env.SPORTS_IMAGE_MODEL_CACHE || join(tmpdir(), "contentpilot-siglip"));
  const warmInstance = requestCount > 1;
  const modelLoadedBefore = modelLoadedHere;
  const cacheBefore = cacheState(cacheDir);
  const rssBefore = rssMb();
  const jpeg = await syntheticJpeg();

  const result: Record<string, unknown> = {
    smoke: "fn11-siglip-runtime",
    synthetic: true, // synthetic pitch image: proves runtime only, NOT relevance accuracy
    model: { id: IMAGE_MODEL_ID, revision: IMAGE_MODEL_REVISION, dtype: "q8", policy: IMAGE_POLICY_VERSION },
    instance: { id: instanceId, requestNumber: requestCount, warmInstance, uptimeS: Math.round((Date.now() - bootedAt) / 1000), modelLoadedBeforeRequest: modelLoadedBefore },
    runtime: { node: process.version, platform: process.platform, arch: process.arch, region: process.env.VERCEL_REGION ?? null },
    cache: { before: cacheBefore },
    imageSha256: createHash("sha256").update(jpeg).digest("hex").slice(0, 16),
  };

  let error: ReturnType<typeof safeError> | null = null;
  const t0 = Date.now();
  try {
    const first = await scorer(jpeg, "match"); // includes model load (+ download if cache is empty) on a new instance
    const firstMs = Date.now() - t0;
    modelLoadedHere = true;
    const t1 = Date.now();
    const second = await scorer(jpeg, "match"); // pipeline already resident: pure inference
    const inferMs = Date.now() - t1;
    result.timings = { firstCallMs: firstMs, secondCallMs: inferMs, estLoadMs: Math.max(0, firstMs - inferMs) };
    result.scores = { first, second, finite: [first, second].every((s) => Number.isFinite(s.football) && Number.isFinite(s.negative)) };
  } catch (e) {
    error = safeError(e);
  }

  // Fail-closed check through the production validator (its own cache keys; model errors must yield ok:false).
  const t2 = Date.now();
  let verdict: RelevanceVerdict;
  try {
    verdict = await validate(jpeg, { title: "Real Madrid thắng Barcelona", method: "og_image", sourceUrl: "https://example.com/smoke.jpg" }, { scorer: deps.scorer });
  } catch (e) {
    error ??= safeError(e);
    verdict = { ok: false, reason: "model_error" };
  }
  result.qc = { ok: verdict.ok, decision: verdict.ok ? "accept" : "reject", reason: verdict.ok ? null : verdict.reason, ms: Date.now() - t2, note: "synthetic image: a reject is expected and correct; only the absence of model_unavailable/model_error proves the runtime works" };
  result.cache = { ...(result.cache as object), after: cacheState(cacheDir) };
  result.memory = { rssBeforeMb: rssBefore, rssAfterMb: rssMb(), peakRssMb: peakRssMb() };
  result.error = error;
  const runtimeFault = error !== null || (!verdict.ok && (verdict.reason === "model_unavailable" || verdict.reason === "model_error" || verdict.reason === "model_timeout"));
  result.status = runtimeFault ? "RUNTIME_FAILED" : "RUNTIME_OK";
  return result;
}
