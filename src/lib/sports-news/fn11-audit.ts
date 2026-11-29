import "server-only";

import { createHash } from "node:crypto";
import OpenAI from "openai";

import { readOpenAIConfig } from "@/lib/agent/config";
import { CaptionResponseError, writeSportsDraft, type CaptionIssue, type EditorProvider } from "./editor";
import type { SportsNewsItem } from "./feeds";
import { createImageBudget } from "./image-budget";
import { topicOf } from "./image-entities";
import { findSportsPostPhoto } from "./licensed-photo";
import { CaptionQualityError, type CaptionWarning } from "./caption-quality";
import { findSourceSportsPhoto, findSportsPhotoWithFallback, validateFallbackPhoto } from "./source-photo";
import type { ImageQcOutcome } from "./image-acquisition";
import { squareSportsPhoto } from "./square-photo";

/**
 * FN11-D isolated real-output audit harness (dry run). It reuses the PRODUCTION functions for caption generation
 * (writeSportsDraft: prompt, normalization, quality guard), image acquisition (acquireSourceImage), pinned local
 * SigLIP + binary ACCEPT/REJECT QC and the 1080x1080 crop. It imports NO Supabase, Telegram, social, dispatch or
 * worker module: it cannot write to a database, queue or publish (enforced by a source-scan test).
 * Hard cap: 20 provider attempts TOTAL (each attempt counted BEFORE it is sent; failed calls count; SDK retries off).
 */
export const AUDIT_PROVIDER_CAP = 20;
export const AUDIT_MAX_ARTICLES = 20;
export const TELEGRAM_CAPTION_LIMIT = 1024;

export class AuditCapReached extends Error { constructor() { super("fn11_audit_provider_cap_reached"); } }
/** Thrown (before any further request is sent) once a systemic auth/config/quota failure was observed. */
export class AuditHalted extends Error { constructor(readonly signature: string) { super("fn11_audit_halted_systemic_provider_failure"); } }

export type ErrorStage = "provider_http" | "provider_connection" | "provider_timeout" | "provider_abort" | "provider_unknown";
export type ErrorCategory = "auth" | "permission" | "not_found" | "quota" | "rate_limit" | "bad_request" | "server" | "connection" | "timeout" | "abort" | "other";
export type ProviderErrorInfo = { stage: ErrorStage; errorClass: string; status: number | null; code: string | null; category: ErrorCategory; systemic: boolean };
export type ProviderAttempt = { n: number; ok: boolean; ms: number; promptTokens: number | null; completionTokens: number | null; error?: string; errorInfo?: ProviderErrorInfo };

// NOTE: OpenAI SDK errors do NOT set `error.name` (it is always "Error"), so the class is read from the constructor and
// only reported when allowlisted. Provider `code` values are reported only when allowlisted. Never message/headers/body.
const SDK_ERROR_CLASSES = new Set(["APIError", "AuthenticationError", "PermissionDeniedError", "NotFoundError", "BadRequestError", "UnprocessableEntityError", "ConflictError", "RateLimitError", "InternalServerError", "APIConnectionError", "APIConnectionTimeoutError", "APIUserAbortError"]);
const KNOWN_CODES = new Set(["invalid_api_key", "insufficient_quota", "rate_limit_exceeded", "model_not_found", "unsupported_parameter", "unsupported_value", "invalid_value", "context_length_exceeded", "invalid_request_error", "billing_not_active", "access_terminated", "unsupported_country_region_territory"]);

/** Safe, allowlisted classification of an error thrown by the provider call (never leaks message/headers/body/secrets). */
export function classifyProviderError(error: unknown): ProviderErrorInfo {
  const rawClass = typeof error === "object" && error !== null ? (error as { constructor?: { name?: unknown } }).constructor?.name : undefined;
  const errorClass = typeof rawClass === "string" && SDK_ERROR_CLASSES.has(rawClass) ? rawClass : "UnknownError";
  const e = (typeof error === "object" && error !== null ? error : {}) as { status?: unknown; code?: unknown; type?: unknown };
  const status = typeof e.status === "number" && Number.isInteger(e.status) && e.status >= 100 && e.status <= 599 ? e.status : null;
  const rawCode = typeof e.code === "string" ? e.code : typeof e.type === "string" ? e.type : null;
  const code = rawCode && KNOWN_CODES.has(rawCode) ? rawCode : null;
  if (errorClass === "APIConnectionTimeoutError") return { stage: "provider_timeout", errorClass, status, code, category: "timeout", systemic: false };
  if (errorClass === "APIUserAbortError") return { stage: "provider_abort", errorClass, status, code, category: "abort", systemic: false };
  if (errorClass === "APIConnectionError") return { stage: "provider_connection", errorClass, status, code, category: "connection", systemic: false };
  if (status === null) return { stage: "provider_unknown", errorClass, status, code, category: "other", systemic: false };
  const quota = code === "insufficient_quota" || code === "billing_not_active";
  const category: ErrorCategory = status === 401 ? "auth" : status === 403 ? "permission" : status === 404 ? "not_found" : status === 429 ? (quota ? "quota" : "rate_limit")
    : status === 400 || status === 422 ? "bad_request" : status >= 500 ? "server" : "other";
  // Systemic = retrying other articles cannot succeed: bad key, no permission, unknown model/endpoint, exhausted quota.
  const systemic = category === "auth" || category === "permission" || category === "not_found" || category === "quota";
  return { stage: "provider_http", errorClass, status, code, category, systemic };
}

/** Links an error thrown by the provider call to its safe classification so auditStory can tell provider vs local failures. */
const errorOf = new WeakMap<object, ProviderErrorInfo>();
const infoFor = (e: unknown) => (typeof e === "object" && e !== null ? errorOf.get(e) : undefined);
const signatureOf = (i: ProviderErrorInfo) => `${i.stage}:${i.errorClass}:${i.status ?? "-"}:${i.code ?? "-"}`;
export const AUDIT_REPEAT_HALT = 3; // N consecutive identical failures => treat as systemic and stop spending attempts

/** Counts every attempt against the cap before sending; never retries; records usage. `inner` is injectable for tests (labelled MOCK there). */
export function createCountedProvider(inner: EditorProvider, cap: number = AUDIT_PROVIDER_CAP) {
  const hard = Math.min(cap, AUDIT_PROVIDER_CAP);
  const attempts: ProviderAttempt[] = [];
  let halted: string | null = null;
  const state = { get halted() { return halted; } };
  // `this` is preserved by calling through the original object path (no detached method reference).
  const wrapped = {
    chat: { completions: { create: async (body: never, options?: never) => {
      if (halted) throw new AuditHalted(halted);
      if (attempts.length >= hard) throw new AuditCapReached();
      const entry: ProviderAttempt = { n: attempts.length + 1, ok: false, ms: 0, promptTokens: null, completionTokens: null };
      attempts.push(entry);
      const started = performance.now();
      try {
        const completions = inner.client.chat.completions as unknown as { create: (b: unknown, o?: unknown) => Promise<{ usage?: { prompt_tokens?: number; completion_tokens?: number } }> };
        const response = await completions.create(body, { ...((options as unknown as object | undefined) ?? {}), maxRetries: 0 });
        entry.ok = true;
        entry.promptTokens = response.usage?.prompt_tokens ?? null;
        entry.completionTokens = response.usage?.completion_tokens ?? null;
        return response;
      } catch (error) {
        const info = classifyProviderError(error);
        entry.errorInfo = info;
        if (typeof error === "object" && error !== null) errorOf.set(error, info);
        entry.error = info.errorClass; // never message/headers (could echo request data)
        const sig = signatureOf(info);
        const tail = attempts.slice(-AUDIT_REPEAT_HALT);
        if (info.systemic || (tail.length === AUDIT_REPEAT_HALT && tail.every((a) => a.errorInfo && signatureOf(a.errorInfo) === sig))) halted = sig;
        throw error;
      } finally { entry.ms = Math.round(performance.now() - started); }
    } } },
  } as unknown as EditorProvider["client"];
  return { provider: { client: wrapped, model: inner.model } satisfies EditorProvider, attempts, state, get remaining() { return hard - attempts.length; } };
}

/** Real provider from the runner env. null => BLOCKED (fail closed; nothing is mocked). maxRetries is 0. */
export function createRealProvider(): EditorProvider | null {
  const config = readOpenAIConfig();
  if (!config) return null;
  return { client: new OpenAI({ apiKey: config.apiKey, maxRetries: 0, timeout: 20_000 }), model: config.model };
}

export type StoryKind = "match" | "transfer" | "coach_statement" | "injury" | "youth" | "other";
export function storyKind(item: Pick<SportsNewsItem, "title" | "summary">): StoryKind {
  const text = `${item.title} ${item.summary}`.toLowerCase();
  if (/\bu-?(1[5-9]|2[0-3])\b/.test(text)) return "youth";
  const topic = topicOf(item.title);
  if (topic === "injury") return "injury";
  if (topic === "transfer") return "transfer";
  if (topic === "press_conference" || /(hlv|huấn luyện viên|nói|cho biết|tuyên bố)/.test(text)) return "coach_statement";
  return topic === "match" ? "match" : "other";
}

/** Deterministic diverse sample: round-robin over kinds (newest first within a kind), max `limit`. No cherry-picking by outcome. */
export function selectAuditArticles(articles: SportsNewsItem[], limit: number = AUDIT_MAX_ARTICLES): (SportsNewsItem & { kind: StoryKind })[] {
  const lanes = new Map<StoryKind, (SportsNewsItem & { kind: StoryKind })[]>();
  for (const item of [...articles].sort((a, b) => b.publishedAt - a.publishedAt)) {
    const kind = storyKind(item);
    lanes.set(kind, [...(lanes.get(kind) ?? []), { ...item, kind }]);
  }
  const order: StoryKind[] = ["match", "transfer", "coach_statement", "injury", "youth", "other"];
  const picked: (SportsNewsItem & { kind: StoryKind })[] = [];
  while (picked.length < Math.min(limit, AUDIT_MAX_ARTICLES)) {
    let progressed = false;
    for (const kind of order) {
      const next = lanes.get(kind)?.shift();
      if (next && picked.length < Math.min(limit, AUDIT_MAX_ARTICLES)) { picked.push(next); progressed = true; }
    }
    if (!progressed) break;
  }
  return picked;
}

const EMOJI = /\p{Extended_Pictographic}/u;
const EMOJI_RUN = /(?:\p{Extended_Pictographic}[️‍]*)+/gu;
/** Heuristic formatting checks only (NOT a semantic or factual evaluation). */
export function captionHeuristics(draft: { title: string; body: string }) {
  const rendered = `${draft.title}\n\n${draft.body}`;
  const paragraphs = draft.body.split(/\n\n/);
  const midParagraphEmoji = paragraphs.some((p) => [...p.matchAll(EMOJI_RUN)].some((m) => {
    const before = p.slice(0, m.index).trim(), after = p.slice((m.index ?? 0) + m[0].length).trim();
    return before !== "" && after !== "";
  }));
  return {
    renderedLength: rendered.length, withinTelegramLimit: rendered.length <= TELEGRAM_CAPTION_LIMIT,
    emojiCount: (rendered.match(EMOJI_RUN) ?? []).length, hasEmoji: EMOJI.test(rendered), midParagraphEmoji,
    opening: draft.body.split(/\s+/).slice(0, 4).join(" ").toLowerCase(),
  };
}

export type StoryResult = {
  index: number; kind: StoryKind; source: string; url: string; title: string; summaryExcerpt: string;
  caption: { status: "generated" | "guard_rejected" | "provider_error" | "local_error" | "cap_reached" | "halted"; guardReason?: string; guardDetail?: { offending: string[]; source: string[] }; warnings?: CaptionWarning[]; stage?: string; errorInfo?: ProviderErrorInfo; schemaIssues?: CaptionIssue[]; finishReason?: string | null; title?: string; body?: string; heuristics?: ReturnType<typeof captionHeuristics>; ms: number };
  image: { decision: "accept" | "reject" | "not_attempted"; method?: string; imageUrl?: string; sha256?: string; width?: number; height?: number; cropped1080?: boolean; qc?: unknown; candidates: ImageQcOutcome[]; budgetUsed: number; ms: number; visualReview: "pending_human" };
  wouldPublish: boolean; // dry-run verdict only; nothing is ever sent or stored
};

export type StoryDeps = { writer?: typeof writeSportsDraft; findSource?: typeof findSourceSportsPhoto; findFallback?: typeof findSportsPostPhoto; findWithFallback?: typeof findSportsPhotoWithFallback; validateFallback?: typeof validateFallbackPhoto; square?: typeof squareSportsPhoto };

/** One story: caption (counted) -> image acquisition/QC (production path) -> crop. Never writes/sends; never throws except unexpected bugs. */
export async function auditStory(index: number, item: SportsNewsItem & { kind: StoryKind }, provider: EditorProvider, deps: StoryDeps = {}): Promise<StoryResult> {
  const writer = deps.writer ?? writeSportsDraft, findSource = deps.findSource ?? findSourceSportsPhoto;
  const findWithFallback = deps.findWithFallback ?? findSportsPhotoWithFallback, findFallback = deps.findFallback ?? findSportsPostPhoto, validateFallback = deps.validateFallback ?? validateFallbackPhoto, square = deps.square ?? squareSportsPhoto;
  const result: StoryResult = {
    index, kind: item.kind, source: item.source, url: item.url, title: item.title, summaryExcerpt: item.summary.slice(0, 300),
    caption: { status: "provider_error", ms: 0 },
    image: { decision: "not_attempted", candidates: [], budgetUsed: 0, ms: 0, visualReview: "pending_human" }, wouldPublish: false,
  };
  let draft: Awaited<ReturnType<typeof writeSportsDraft>> | null = null;
  const t0 = performance.now();
  try {
    draft = await writer(item, provider);
    result.caption = { status: "generated", title: draft.title, body: draft.body, heuristics: captionHeuristics(draft), ...(draft.captionWarnings?.length ? { warnings: draft.captionWarnings } : {}), ms: 0 };
  } catch (error) {
    const providerInfo = infoFor(error);
    result.caption = error instanceof CaptionQualityError ? { status: "guard_rejected", guardReason: error.reason, ...(error.detail ? { guardDetail: error.detail } : {}), stage: "local_guard", ms: 0 }
      : error instanceof AuditCapReached ? { status: "cap_reached", ms: 0 }
      : error instanceof AuditHalted ? { status: "halted", guardReason: error.signature, ms: 0 }
      : providerInfo ? { status: "provider_error", stage: providerInfo.stage, errorInfo: providerInfo, ms: 0 }
      : error instanceof CaptionResponseError ? { status: "local_error", stage: "local_parse_or_validation", guardReason: error.reason, schemaIssues: error.issues, finishReason: error.finishReason, ms: 0 }
      // Provider call succeeded (or never ran) but parsing/validation of its response threw locally: NOT a provider error.
      : { status: "local_error", stage: "local_parse_or_validation", guardReason: error instanceof Error ? (error.constructor.name === "ZodError" || error.name === "ZodError" ? "ZodError" : error.name) : "error", ms: 0 };
  }
  result.caption.ms = Math.round(performance.now() - t0);
  // The image path is audited for EVERY story (incl. caption-rejected ones) so coverage is not cherry-picked; it costs no provider calls.
  const t1 = performance.now();
  const budget = createImageBudget();
  const photo = await findWithFallback(item, draft, budget, (o) => { if (result.image.candidates.length < 10) result.image.candidates.push({ ...o, url: o.url.slice(0, 300) }); }, { source: findSource, find: findFallback, validate: validateFallback });
  result.image.budgetUsed = budget.used;
  if (photo) {
    const bytes = Buffer.from(photo.image, "base64");
    let squared: Uint8Array | null = null;
    try { squared = await square(bytes); } catch { squared = null; }
    const m = photo.metadata as { source: string; method: string; width: number; height: number; qc?: unknown };
    result.image = { ...result.image, decision: squared ? "accept" : "reject", method: m.method, imageUrl: m.source.slice(0, 300), sha256: createHash("sha256").update(bytes).digest("hex"), width: m.width, height: m.height, cropped1080: Boolean(squared), qc: m.qc };
    // Report the winning candidate too (previously accepted stories showed candidates=[]).
    result.image.candidates.push(squared ? { url: m.source.slice(0, 300), method: m.method, decision: "accept", reason: "accepted" } : { url: m.source.slice(0, 300), method: m.method, decision: "reject", reason: "download_or_technical_invalid" });
  } else result.image.decision = "reject";
  result.image.ms = Math.round(performance.now() - t1);
  result.wouldPublish = result.caption.status === "generated" && result.image.decision === "accept"; // No Image No Publish
  return result;
}

export function summarize(results: StoryResult[], attempts: ProviderAttempt[], model: string) {
  const n = results.length, count = (f: (r: StoryResult) => boolean) => results.filter(f).length;
  const openings = new Map<string, number>();
  for (const r of results) if (r.caption.heuristics) openings.set(r.caption.heuristics.opening, (openings.get(r.caption.heuristics.opening) ?? 0) + 1);
  const generated = results.filter((r) => r.caption.heuristics);
  return {
    articlesAudited: n, providerModel: model, providerAttempts: attempts.length, providerSucceeded: attempts.filter((a) => a.ok).length, providerCap: AUDIT_PROVIDER_CAP,
    promptTokens: attempts.some((a) => a.promptTokens !== null) ? attempts.reduce((s, a) => s + (a.promptTokens ?? 0), 0) : null,
    completionTokens: attempts.some((a) => a.completionTokens !== null) ? attempts.reduce((s, a) => s + (a.completionTokens ?? 0), 0) : null,
    costUsd: null as null, costNote: "unknown: price not read from provider; compute from tokens + the owner's current price list",
    captionsGenerated: count((r) => r.caption.status === "generated"), captionsWithWarnings: count((r) => (r.caption.warnings?.length ?? 0) > 0), captionsGuardRejected: count((r) => r.caption.status === "guard_rejected"), captionErrors: count((r) => r.caption.status === "provider_error" || r.caption.status === "cap_reached" || r.caption.status === "halted"), captionLocalErrors: count((r) => r.caption.status === "local_error"),
    errorBreakdown: Object.entries(attempts.filter((a) => a.errorInfo).reduce<Record<string, number>>((m, a) => { const k = `${a.errorInfo!.stage}/${a.errorInfo!.errorClass}/${a.errorInfo!.status ?? "-"}/${a.errorInfo!.code ?? "-"}/${a.errorInfo!.category}`; m[k] = (m[k] ?? 0) + 1; return m; }, {})).map(([signature, count]) => ({ signature, count })),
    imageAccepted: count((r) => r.image.decision === "accept"), imageRejected: count((r) => r.image.decision === "reject"),
    wouldPublish: count((r) => r.wouldPublish),
    imageCoverageNote: "coverage = accepted/audited; accepted-image RELEVANCE is pending human visual review (not measured here)",
    heuristics: { overTelegramLimit: generated.filter((r) => !r.caption.heuristics!.withinTelegramLimit).length, midParagraphEmoji: generated.filter((r) => r.caption.heuristics!.midParagraphEmoji).length, noEmoji: generated.filter((r) => !r.caption.heuristics!.hasEmoji).length, repeatedOpenings: [...openings].filter(([, c]) => c > 1).map(([o, c]) => ({ opening: o, count: c })), note: "format heuristics only; NOT semantic/factual verification" },
    factualFidelity: "pending human review (score order, winner, names, quotes); the quality guard only checks number/quote grounding heuristically",
  };
}

/** Whole dry run. Caller supplies articles (production feed collection in the owner-run workflow) and provider.
 * COMPLETE only when >=1 article was audited AND >=1 provider call succeeded; otherwise INCOMPLETE (never a success claim).
 * Results gathered so far are always returned (callers persist them, even on partial runs). */
export async function runAudit(articles: SportsNewsItem[], real: EditorProvider | null, deps: StoryDeps = {}, cap: number = AUDIT_PROVIDER_CAP) {
  if (!real) return { status: "BLOCKED" as const, reason: "provider credentials unavailable; nothing mocked, nothing attempted", providerAttempts: 0 };
  const counted = createCountedProvider(real, cap);
  const selected = selectAuditArticles(articles);
  const results: StoryResult[] = [];
  let unexpected: string | null = null;
  try { for (const [i, item] of selected.entries()) results.push(await auditStory(i + 1, item, counted.provider, deps)); }
  catch (error) { unexpected = error instanceof Error ? error.constructor.name : "error"; }
  const summary = summarize(results, counted.attempts, real.model);
  const reasons: string[] = [];
  if (results.length === 0) reasons.push("zero_articles_audited");
  if (summary.providerSucceeded === 0) reasons.push("zero_provider_successes");
  if (counted.state.halted) reasons.push(`halted_systemic_failure:${counted.state.halted}`);
  if (unexpected) reasons.push(`unexpected_error:${unexpected}`);
  return { status: reasons.length === 0 ? ("COMPLETE" as const) : ("INCOMPLETE" as const), incompleteReasons: reasons, summary, attempts: counted.attempts, results };
}

/** D4c: a successful provider call is NOT a valid caption. Probes must report this verdict, not just `attempts[].ok`. */
export function probeVerdict(attempts: ProviderAttempt[], caption: StoryResult["caption"]): "CAPTION_VALID" | "PROVIDER_OK_CAPTION_INVALID" | "PROVIDER_FAILED" {
  if (!attempts.some((a) => a.ok)) return "PROVIDER_FAILED";
  return caption.status === "generated" ? "CAPTION_VALID" : "PROVIDER_OK_CAPTION_INVALID";
}
