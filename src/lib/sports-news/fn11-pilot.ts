import "server-only";

import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

import type { EditorProvider } from "./editor";
import type { SportsNewsItem } from "./feeds";
import { classifyFootballRelevance } from "./football-relevance";
import {
  auditStory, createCountedProvider, storyKind, TELEGRAM_CAPTION_LIMIT,
  type ProviderAttempt, type StoryDeps, type StoryKind, type StoryResult,
} from "./fn11-audit";

/**
 * FN11-D5 content pilot harness (INERT by default). Reuses the audit/production path: real `writeSportsDraft` caption
 * generation (+ normalization + quality guard; the numeric warning is advisory only), production image acquisition,
 * pinned local SigLIP binary ACCEPT/REJECT QC and the 1080x1080 crop. It imports NO database, Telegram, social, dispatch or
 * worker module, never writes anywhere except the optional local artifact directory, and never publishes.
 *
 * Budget gate: at most PILOT_PROVIDER_CAP (5) caption-provider attempts TOTAL, counted before sending (failures count),
 * SDK retries off, no scoring calls, no image AI calls. Without the explicit approval token the run is BLOCKED with zero calls.
 */
export const PILOT_PROVIDER_CAP = 5;
export const PILOT_MAX_ARTICLES = 5;
/** The owner must set FN11_D5_BUDGET_APPROVAL to exactly this value in the (future, separately approved) run. */
export const PILOT_BUDGET_APPROVAL = "APPROVE_FN11_D5_MAX_5_CAPTION_CALLS";
export const PILOT_MIN_SUMMARY_CHARS = 160;
export const PILOT_MIN_TITLE_CHARS = 15;
export const PILOT_CAPTION_CHAR_LIMIT = 1000;

const canonicalUrl = (url: string) => { try { const u = new URL(url); u.hash = ""; u.search = ""; return u.href.replace(/\/$/, "").toLowerCase(); } catch { return url.toLowerCase(); } };
const tokens = (text: string) => new Set(text.toLowerCase().normalize("NFC").split(/[^\p{L}\p{N}]+/u).filter((t) => t.length > 2));
const similarity = (a: Set<string>, b: Set<string>) => {
  if (a.size === 0 || b.size === 0) return 0;
  let shared = 0; for (const t of a) if (b.has(t)) shared++;
  return shared / (a.size + b.size - shared);
};

export type PilotSelection = {
  selected: (SportsNewsItem & { kind: StoryKind })[];
  skipped: { insufficientSource: number; duplicateUrl: number; duplicateEvent: number; nonFootball: number };
};

/** Up to 5 DISTINCT real stories with enough source material; diverse kinds when available; newest first within a kind. Never invents items. */
export function selectPilotArticles(articles: SportsNewsItem[], limit: number = PILOT_MAX_ARTICLES): PilotSelection {
  const max = Math.min(limit, PILOT_MAX_ARTICLES);
  const skipped = { insufficientSource: 0, duplicateUrl: 0, duplicateEvent: 0, nonFootball: 0 };
  const seenUrls = new Set<string>();
  const lanes = new Map<StoryKind, (SportsNewsItem & { kind: StoryKind })[]>();
  for (const item of [...articles].sort((a, b) => b.publishedAt - a.publishedAt)) {
    if (item.summary.trim().length < PILOT_MIN_SUMMARY_CHARS || item.title.trim().length < PILOT_MIN_TITLE_CHARS) { skipped.insufficientSource++; continue; }
    if (!classifyFootballRelevance(item).football) { skipped.nonFootball++; continue; } // before any paid call
    const key = canonicalUrl(item.url);
    if (seenUrls.has(key)) { skipped.duplicateUrl++; continue; }
    seenUrls.add(key);
    const kind = storyKind(item);
    lanes.set(kind, [...(lanes.get(kind) ?? []), { ...item, kind }]);
  }
  const order: StoryKind[] = ["match", "transfer", "coach_statement", "injury", "youth", "other"];
  const selected: (SportsNewsItem & { kind: StoryKind })[] = [];
  const picked: Set<string>[] = [];
  let progressed = true;
  while (selected.length < max && progressed) {
    progressed = false;
    for (const kind of order) {
      const lane = lanes.get(kind);
      while (lane?.length && selected.length < max) {
        const next = lane.shift()!;
        const t = tokens(`${next.title} ${next.summary}`);
        if (picked.some((p) => similarity(p, t) >= 0.5)) { skipped.duplicateEvent++; continue; } // same event from another outlet
        picked.push(t); selected.push(next); progressed = true; break;
      }
    }
  }
  return { selected, skipped };
}

const EMOJI_RUN = /(?:\p{Extended_Pictographic}[️‍]*)+/gu;
export const bodyWordCount = (body: string) => body.split(/\s+/).filter(Boolean).length;
/** Informational only: which documented body-length band the draft falls in (target, not a pass/fail gate). */
export const lengthBand = (words: number) => words < 50 ? "below_50" : words <= 80 ? "50-80" : words <= 110 ? "80-110" : words <= 140 ? "110-140" : words <= 170 ? "140-170" : "above_170";

export type PilotStoryReport = {
  index: number; kind: StoryKind;
  source: { name: string; url: string; publishedAt: string | null; summaryChars: number; summaryExcerpt: string };
  caption: { status: StoryResult["caption"]["status"]; guardReason?: string; stage?: string; title?: string; body?: string; bodyWords?: number; lengthBand?: string; totalUtf16Length?: number; withinTelegramLimit?: boolean; within1000?: boolean; emoji?: string[]; emojiCount?: number; midParagraphEmoji?: boolean; warnings: StoryResult["caption"]["warnings"]; ms: number };
  image: {
    decision: StoryResult["image"]["decision"]; method?: string; imageUrl?: string; sha256?: string; width?: number; height?: number; cropped1080: boolean;
    previewFile: string | null; previewSha256: string | null; qc?: unknown; candidates: StoryResult["image"]["candidates"];
    /** Rights are NOT verified (no license module by owner decision): provenance only; Commons metadata, when present, is passed through. */
    rights: string; license: string | null;
  };
  /** Dry-run candidate flag ONLY (caption generated AND image ACCEPT). Never "publishable": human review is pending; rejected-image posts are never candidates. */
  candidateForHumanReview: boolean;
  humanReview: { image: "pending_human"; editorial: "pending_human" };
};

export type PilotReport =
  | { status: "BLOCKED"; reason: string; providerAttempts: 0; dryRun: true }
  | { status: "COMPLETE" | "INCOMPLETE"; incompleteReasons: string[]; dryRun: true; checkedOutCommit?: string | null;
      selection: { requested: number; selected: number; skipped: PilotSelection["skipped"] };
      provider: { model: string; attempts: number; succeeded: number; cap: number; retries: 0; promptTokens: number | null; completionTokens: number | null; costUsd: null; costNote: string; scoringCalls: 0; imageAiCalls: 0 };
      stories: PilotStoryReport[]; attempts: ProviderAttempt[];
      summary: { captionsGenerated: number; captionsWithWarnings: number; imageAccepted: number; imageRejected: number; candidatesForHumanReview: number; notCandidates: number; note: string } };

export type PilotRunOptions = { approval?: string | undefined; deps?: StoryDeps; cap?: number; limit?: number };

/** Fail-closed pilot run. `previews` receives the cropped 1080x1080 JPEG bytes of ACCEPTED images (index -> bytes) for local artifacts only. */
export async function runPilot(articles: SportsNewsItem[], real: EditorProvider | null, options: PilotRunOptions = {}): Promise<{ report: PilotReport; previews: Map<number, Uint8Array> }> {
  const previews = new Map<number, Uint8Array>();
  if (options.approval !== PILOT_BUDGET_APPROVAL) return { report: { status: "BLOCKED", reason: "budget approval token missing or wrong; zero provider calls", providerAttempts: 0, dryRun: true }, previews };
  if (!real) return { report: { status: "BLOCKED", reason: "provider credentials unavailable; nothing mocked, zero provider calls", providerAttempts: 0, dryRun: true }, previews };
  const cap = Math.min(options.cap ?? PILOT_PROVIDER_CAP, PILOT_PROVIDER_CAP);
  const counted = createCountedProvider(real, cap);
  const selection = selectPilotArticles(articles, options.limit);
  const stories: PilotStoryReport[] = [];
  let unexpected: string | null = null;
  try {
    for (const [i, item] of selection.selected.entries()) {
      const index = i + 1, baseSquare = options.deps?.square;
      let squaredBytes: Uint8Array | null = null;
      const deps: StoryDeps = { ...options.deps, square: async (bytes) => {
        const out = await (baseSquare ?? (await import("./square-photo")).squareSportsPhoto)(bytes);
        squaredBytes = out; return out;
      } };
      const result = await auditStory(index, item, counted.provider, deps);
      if (result.image.decision === "accept" && squaredBytes) previews.set(index, squaredBytes);
      stories.push(toStoryReport(result, item, previews.get(index) ?? null));
    }
  } catch (error) { unexpected = error instanceof Error ? error.constructor.name : "error"; }
  const succeeded = counted.attempts.filter((a) => a.ok).length;
  const reasons: string[] = [];
  if (stories.length === 0) reasons.push("zero_articles");
  if (succeeded === 0) reasons.push("zero_provider_successes");
  if (counted.state.halted) reasons.push(`halted_systemic_failure:${counted.state.halted}`);
  if (unexpected) reasons.push(`unexpected_error:${unexpected}`);
  const usage = (k: "promptTokens" | "completionTokens") => counted.attempts.some((a) => a[k] !== null) ? counted.attempts.reduce((s, a) => s + (a[k] ?? 0), 0) : null;
  const candidates = stories.filter((s) => s.candidateForHumanReview).length;
  return { previews, report: {
    status: reasons.length === 0 ? "COMPLETE" : "INCOMPLETE", incompleteReasons: reasons, dryRun: true,
    selection: { requested: options.limit ?? PILOT_MAX_ARTICLES, selected: stories.length, skipped: selection.skipped },
    provider: { model: real.model, attempts: counted.attempts.length, succeeded, cap, retries: 0, promptTokens: usage("promptTokens"), completionTokens: usage("completionTokens"), costUsd: null, costNote: "unknown: not read from provider; compute from tokens and the owner's price list", scoringCalls: 0, imageAiCalls: 0 },
    stories, attempts: counted.attempts,
    summary: { captionsGenerated: stories.filter((s) => s.caption.status === "generated").length, captionsWithWarnings: stories.filter((s) => s.caption.warnings?.length).length, imageAccepted: stories.filter((s) => s.image.decision === "accept").length, imageRejected: stories.filter((s) => s.image.decision === "reject").length, candidatesForHumanReview: candidates, notCandidates: stories.length - candidates,
      note: "NOTHING is publishable from this report: human visual + editorial review are pending; image-rejected posts are never candidates" },
  } };
}

function toStoryReport(r: StoryResult, item: SportsNewsItem, preview: Uint8Array | null): PilotStoryReport {
  const draft = r.caption.title !== undefined && r.caption.body !== undefined ? { title: r.caption.title, body: r.caption.body } : null;
  const rendered = draft ? `${draft.title}\n\n${draft.body}` : null;
  const words = draft ? bodyWordCount(draft.body) : undefined;
  const license = (r.image.qc && typeof r.image.qc === "object" && "license" in r.image.qc && typeof (r.image.qc as { license: unknown }).license === "string") ? (r.image.qc as { license: string }).license : null;
  return {
    index: r.index, kind: r.kind,
    source: { name: item.source, url: item.url, publishedAt: Number.isFinite(item.publishedAt) ? new Date(item.publishedAt).toISOString() : null, summaryChars: item.summary.length, summaryExcerpt: r.summaryExcerpt },
    caption: { status: r.caption.status, ...(r.caption.guardReason ? { guardReason: r.caption.guardReason } : {}), ...(r.caption.stage ? { stage: r.caption.stage } : {}), ...(draft ? { title: draft.title, body: draft.body, bodyWords: words, lengthBand: lengthBand(words!), totalUtf16Length: rendered!.length, withinTelegramLimit: rendered!.length <= TELEGRAM_CAPTION_LIMIT, within1000: rendered!.length <= PILOT_CAPTION_CHAR_LIMIT, emoji: (rendered!.match(EMOJI_RUN) ?? []), emojiCount: (rendered!.match(EMOJI_RUN) ?? []).length, midParagraphEmoji: r.caption.heuristics?.midParagraphEmoji ?? false } : {}), warnings: r.caption.warnings ?? [], ms: r.caption.ms },
    image: {
      decision: r.image.decision, ...(r.image.method ? { method: r.image.method } : {}), ...(r.image.imageUrl ? { imageUrl: r.image.imageUrl } : {}), ...(r.image.sha256 ? { sha256: r.image.sha256 } : {}),
      ...(r.image.width ? { width: r.image.width } : {}), ...(r.image.height ? { height: r.image.height } : {}), cropped1080: r.image.cropped1080 ?? false,
      previewFile: preview ? `preview-${r.index}.jpg` : null, previewSha256: preview ? createHash("sha256").update(preview).digest("hex") : null,
      ...(r.image.qc !== undefined ? { qc: r.image.qc } : {}), candidates: r.image.candidates,
      rights: "not verified (no license module by owner decision); provenance recorded, publisher/provider reuse terms apply", license,
    },
    candidateForHumanReview: r.caption.status === "generated" && r.image.decision === "accept" && preview !== null,
    humanReview: { image: "pending_human", editorial: "pending_human" },
  };
}

/** Writes the sanitized report + local preview JPEGs of ACCEPTED images. Only touches `dir`; contains no secrets/headers/raw errors. */
export function writePilotArtifacts(dir: string, report: PilotReport, previews: Map<number, Uint8Array>, extra: Record<string, unknown> = {}) {
  mkdirSync(dir, { recursive: true });
  for (const [index, bytes] of previews) writeFileSync(join(dir, `preview-${index}.jpg`), bytes);
  writeFileSync(join(dir, "fn11-d5-pilot-report.json"), JSON.stringify({ generatedAt: new Date().toISOString(), ...extra, ...report }, null, 2));
}
