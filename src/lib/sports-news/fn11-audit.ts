import "server-only";

import { createHash } from "node:crypto";
import OpenAI from "openai";

import { readOpenAIConfig } from "@/lib/agent/config";
import { writeSportsDraft, type EditorProvider } from "./editor";
import type { SportsNewsItem } from "./feeds";
import { createImageBudget } from "./image-budget";
import { topicOf } from "./image-entities";
import { findSportsPostPhoto } from "./licensed-photo";
import { CaptionQualityError } from "./caption-quality";
import { findSourceSportsPhoto, validateFallbackPhoto } from "./source-photo";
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

export type ProviderAttempt = { n: number; ok: boolean; ms: number; promptTokens: number | null; completionTokens: number | null; error?: string };

/** Counts every attempt against the cap before sending; never retries; records usage. `inner` is injectable for tests (labelled MOCK there). */
export function createCountedProvider(inner: EditorProvider, cap: number = AUDIT_PROVIDER_CAP) {
  const hard = Math.min(cap, AUDIT_PROVIDER_CAP);
  const attempts: ProviderAttempt[] = [];
  const wrapped = {
    chat: { completions: { create: async (body: never, options?: never) => {
      if (attempts.length >= hard) throw new AuditCapReached();
      const entry: ProviderAttempt = { n: attempts.length + 1, ok: false, ms: 0, promptTokens: null, completionTokens: null };
      attempts.push(entry);
      const started = performance.now();
      try {
        const response = await (inner.client.chat.completions.create as (b: unknown, o?: unknown) => Promise<{ usage?: { prompt_tokens?: number; completion_tokens?: number } }>)(body, { ...((options as unknown as object | undefined) ?? {}), maxRetries: 0 });
        entry.ok = true;
        entry.promptTokens = response.usage?.prompt_tokens ?? null;
        entry.completionTokens = response.usage?.completion_tokens ?? null;
        return response;
      } catch (error) {
        entry.error = error instanceof Error ? error.name : "error"; // never message/headers (could echo request data)
        throw error;
      } finally { entry.ms = Math.round(performance.now() - started); }
    } } },
  } as unknown as EditorProvider["client"];
  return { provider: { client: wrapped, model: inner.model } satisfies EditorProvider, attempts, get remaining() { return hard - attempts.length; } };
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
  caption: { status: "generated" | "guard_rejected" | "provider_error" | "cap_reached"; guardReason?: string; title?: string; body?: string; heuristics?: ReturnType<typeof captionHeuristics>; ms: number };
  image: { decision: "accept" | "reject" | "not_attempted"; method?: string; imageUrl?: string; sha256?: string; width?: number; height?: number; cropped1080?: boolean; qc?: unknown; candidates: ImageQcOutcome[]; budgetUsed: number; ms: number; visualReview: "pending_human" };
  wouldPublish: boolean; // dry-run verdict only; nothing is ever sent or stored
};

export type StoryDeps = { writer?: typeof writeSportsDraft; findSource?: typeof findSourceSportsPhoto; findFallback?: typeof findSportsPostPhoto; validateFallback?: typeof validateFallbackPhoto; square?: typeof squareSportsPhoto };

/** One story: caption (counted) -> image acquisition/QC (production path) -> crop. Never writes/sends; never throws except unexpected bugs. */
export async function auditStory(index: number, item: SportsNewsItem & { kind: StoryKind }, provider: EditorProvider, deps: StoryDeps = {}): Promise<StoryResult> {
  const writer = deps.writer ?? writeSportsDraft, findSource = deps.findSource ?? findSourceSportsPhoto;
  const findFallback = deps.findFallback ?? findSportsPostPhoto, validateFallback = deps.validateFallback ?? validateFallbackPhoto, square = deps.square ?? squareSportsPhoto;
  const result: StoryResult = {
    index, kind: item.kind, source: item.source, url: item.url, title: item.title, summaryExcerpt: item.summary.slice(0, 300),
    caption: { status: "provider_error", ms: 0 },
    image: { decision: "not_attempted", candidates: [], budgetUsed: 0, ms: 0, visualReview: "pending_human" }, wouldPublish: false,
  };
  let draft: Awaited<ReturnType<typeof writeSportsDraft>> | null = null;
  const t0 = performance.now();
  try {
    draft = await writer(item, provider);
    result.caption = { status: "generated", title: draft.title, body: draft.body, heuristics: captionHeuristics(draft), ms: 0 };
  } catch (error) {
    result.caption = error instanceof CaptionQualityError ? { status: "guard_rejected", guardReason: error.reason, ms: 0 }
      : error instanceof AuditCapReached ? { status: "cap_reached", ms: 0 } : { status: "provider_error", guardReason: error instanceof Error ? error.name : "error", ms: 0 };
  }
  result.caption.ms = Math.round(performance.now() - t0);
  // The image path is audited for EVERY story (incl. caption-rejected ones) so coverage is not cherry-picked; it costs no provider calls.
  const t1 = performance.now();
  const budget = createImageBudget();
  const photo = await findSource(item, budget, (o) => { if (result.image.candidates.length < 10) result.image.candidates.push({ ...o, url: o.url.slice(0, 300) }); })
    ?? (draft?.photoSubject && !budget.exhausted
      ? await validateFallback(await findFallback(draft.photoSubject, draft.matchPhoto ?? undefined, draft.photoNeedsAction), item, { budget }) : null);
  result.image.budgetUsed = budget.used;
  if (photo) {
    const bytes = Buffer.from(photo.image, "base64");
    let squared: Uint8Array | null = null;
    try { squared = await square(bytes); } catch { squared = null; }
    const m = photo.metadata as { source: string; method: string; width: number; height: number; qc?: unknown };
    result.image = { ...result.image, decision: squared ? "accept" : "reject", method: m.method, imageUrl: m.source.slice(0, 300), sha256: createHash("sha256").update(bytes).digest("hex"), width: m.width, height: m.height, cropped1080: Boolean(squared), qc: m.qc };
    if (!squared) result.image.candidates.push({ url: m.source.slice(0, 300), method: m.method, decision: "reject", reason: "download_or_technical_invalid" });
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
    captionsGenerated: count((r) => r.caption.status === "generated"), captionsGuardRejected: count((r) => r.caption.status === "guard_rejected"), captionErrors: count((r) => r.caption.status === "provider_error" || r.caption.status === "cap_reached"),
    imageAccepted: count((r) => r.image.decision === "accept"), imageRejected: count((r) => r.image.decision === "reject"),
    wouldPublish: count((r) => r.wouldPublish),
    imageCoverageNote: "coverage = accepted/audited; accepted-image RELEVANCE is pending human visual review (not measured here)",
    heuristics: { overTelegramLimit: generated.filter((r) => !r.caption.heuristics!.withinTelegramLimit).length, midParagraphEmoji: generated.filter((r) => r.caption.heuristics!.midParagraphEmoji).length, noEmoji: generated.filter((r) => !r.caption.heuristics!.hasEmoji).length, repeatedOpenings: [...openings].filter(([, c]) => c > 1).map(([o, c]) => ({ opening: o, count: c })), note: "format heuristics only; NOT semantic/factual verification" },
    factualFidelity: "pending human review (score order, winner, names, quotes); the quality guard only checks number/quote grounding heuristically",
  };
}

/** Whole dry run. Caller supplies articles (production feed collection in the owner-run workflow) and provider. */
export async function runAudit(articles: SportsNewsItem[], real: EditorProvider | null, deps: StoryDeps = {}, cap: number = AUDIT_PROVIDER_CAP) {
  if (!real) return { status: "BLOCKED" as const, reason: "provider credentials unavailable; nothing mocked, nothing attempted", providerAttempts: 0 };
  const counted = createCountedProvider(real, cap);
  const selected = selectAuditArticles(articles);
  const results: StoryResult[] = [];
  for (const [i, item] of selected.entries()) results.push(await auditStory(i + 1, item, counted.provider, deps));
  return { status: "COMPLETE" as const, summary: summarize(results, counted.attempts, real.model), attempts: counted.attempts, results };
}
