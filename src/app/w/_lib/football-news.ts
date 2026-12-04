import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";

import {
  type DedupEntry, type PublicationBadge, type ScoreEvidence,
  parseReasonCodes, publicationBadges, scoreEvidence,
} from "@/lib/sports-news/newsroom-model";
import { NEWSROOM_PAGE_SIZE, NEWSROOM_SOURCES, type NewsroomQuery } from "@/lib/sports-news/newsroom-query";
import { createClient } from "@/lib/supabase/server";

export async function recentFootballNews(workspaceId: string, limit: number) {
  const client = await createClient();
  const { data, error } = await client.from("sports_news_items")
    .select("source_url,score,has_image,assessment,created_at,post_id")
    .eq("workspace_id", workspaceId)
    .order("created_at", { ascending: false })
    .limit(limit);
  if (error) throw new Error("football_news_read_failed");
  return data.map((item) => {
    const assessment = item.assessment && typeof item.assessment === "object" && !Array.isArray(item.assessment)
      ? item.assessment : {};
    return {
      ...item,
      title: typeof assessment.title === "string" ? assessment.title : item.source_url,
    };
  });
}

/** Recent semantic-dedup decisions (skipped duplicates and follow-ups) with their structured evidence. RLS applies. */
export async function recentEventDecisions(workspaceId: string, limit: number) {
  const client = await createClient();
  const { data, error } = await client.from("sports_news_event_matches")
    .select("source_url,decision,reasons,evidence,created_at")
    .eq("workspace_id", workspaceId)
    .order("created_at", { ascending: false })
    .limit(limit);
  if (error) throw new Error("football_event_decisions_read_failed");
  return data.map((row) => {
    const reasons = Array.isArray(row.reasons) ? row.reasons : [];
    const evidence = row.evidence && typeof row.evidence === "object" && !Array.isArray(row.evidence) ? row.evidence : {};
    return {
      source_url: row.source_url,
      decision: row.decision,
      created_at: row.created_at,
      reasons: reasons.flatMap((reason) => reason && typeof reason === "object" && !Array.isArray(reason) && typeof reason.code === "string"
        ? [{ code: reason.code, detail: typeof reason.detail === "string" ? reason.detail : null }] : []),
      matchedSourceUrl: typeof evidence.matchedSourceUrl === "string" ? evidence.matchedSourceUrl : null,
      matchedTitle: typeof evidence.matchedTitle === "string" ? evidence.matchedTitle : null,
    };
  });
}

/* ------------------------------------------------------------------ CP02 Newsroom ------------------------------------------------------------------ */

export type NewsroomRow = {
  source_url: string; project_id: string; host: string; title: string; score: number; created_at: string;
  post_id: string | null; has_image: boolean; event_key: string | null;
  evidence: ScoreEvidence | null; publication: PublicationBadge[]; dedup: DedupEntry[];
  /** false when the request/delivery batch hit its cap: the badges may be missing states (never shown as complete). */
  publicationComplete: boolean;
  /** Total dedup records found (the list shows at most DEDUP_SHOWN); dedupComplete=false when a batch hit its cap. */
  dedupTotal: number; dedupComplete: boolean;
};
/** `hasOlder`/`hasNewer`: whether rows exist beyond this page in the visible window (newest-first order). */
export type NewsroomPage = { rows: NewsroomRow[]; hasOlder: boolean; hasNewer: boolean; atFirstPage: boolean };

export const DEDUP_SHOWN = 5;
const PUBLICATION_BATCH_CAP = 500;
const DEDUP_BATCH_CAP = 200;
/** Max characters of URL-encoded `source_url` values per batched request (stays far below proxy URL limits). */
const URL_CHUNK_CHARS = 6000;

const LIST_COLUMNS = "source_url,project_id,score,has_image,assessment,created_at,post_id,event_key";
/** PostgREST filter value in double quotes, so commas/parentheses in URLs cannot change the filter structure. */
const quoteValue = (v: string) => `"${v.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
const hostOf = (url: string) => { try { return new URL(url).hostname; } catch { return "—"; } };
const asObject = (v: unknown): Record<string, unknown> => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {});

type Match = { id: string; source_url: string; decision: "duplicate" | "follow_up"; reasons: unknown; created_at: string; matched_event_key: string | null };

/** Groups URLs into chunks whose encoded length stays bounded, so a page of long URLs never builds an oversized request. */
export function chunkByEncodedLength(values: string[], maxChars = URL_CHUNK_CHARS): string[][] {
  const chunks: string[][] = [];
  let current: string[] = [], size = 0;
  for (const v of values) {
    const len = encodeURIComponent(v).length + 3;
    if (current.length && size + len > maxChars) { chunks.push(current); current = []; size = 0; }
    current.push(v); size += len;
  }
  if (current.length) chunks.push(current);
  return chunks;
}

/** Deterministic dedup history order: newest first, ties by URL then decision (never database/arrival order). */
export function sortDedup(entries: DedupEntry[]): DedupEntry[] {
  return [...entries].sort((x, y) => Date.parse(y.created_at) - Date.parse(x.created_at)
    || x.source_url.localeCompare(y.source_url) || x.decision.localeCompare(y.decision) || x.role.localeCompare(y.role));
}

/**
 * One page of the Newsroom, newest first inside a bounded Dubai-day window, keyset-paginated (no offsets): the order always ends with the primary key.
 * Never selects `image_base64` (only the generated `has_image` flag). Page size + 1 rows tell whether more rows exist
 * in the reading direction without a COUNT. Publication state and dedup history for the page are read with batched queries (bounded count, no N+1).
 * A batch that hits its cap is reported as incomplete instead of being shown as complete.
 * `projectId` (the configured Football HUB project, when known) lets Postgres use the existing (project_id, created_at) index.
 * RLS applies (user client). Throws a generic error on any read failure.
 */
export async function listNewsroom(workspaceId: string, query: NewsroomQuery, options: { now?: number; projectId?: string | null } = {}): Promise<NewsroomPage> {
  const now = options.now ?? Date.now(), projectId = options.projectId ?? null;
  // Untyped: the nested-embed filters below are not representable by the hand-written Database type.
  const client = (await createClient()) as unknown as SupabaseClient;
  const embed = query.status === null ? "" : query.status === "sent" || query.status === "failed"
    ? ",content_posts!inner(publish_deliveries!inner(status))" : ",content_posts!inner(content_publish_requests!inner(status,expires_at))";
  let q = client.from("sports_news_items").select(LIST_COLUMNS + embed).eq("workspace_id", workspaceId);
  if (projectId) q = q.eq("project_id", projectId);

  if (query.source) { const s = NEWSROOM_SOURCES.find((x) => x.host === query.source); if (s) q = q.like("source_url", `${s.origin}/%`); }
  q = q.gte("created_at", query.fromInstant);
  if (query.toInstant) q = q.lt("created_at", query.toInstant);
  const cur = query.cursor;
  if (cur) {
    // Row-value comparison on the sort key (created_at, project_id, source_url); `o`lder = after the cursor, `n`ewer = before it.
    const op = cur.dir === "older" ? "lt" : "gt", t = quoteValue(cur.createdAt), p = quoteValue(cur.projectId), u = quoteValue(cur.sourceUrl);
    // The plain `created_at <=/>= cursor` range is redundant for correctness but is what lets Postgres keep an ordered index scan
    // under PostgREST's prepared (generic) plans; the OR below alone degrades to a bitmap scan of the whole window (measured 35 ms vs 0.3 ms).
    q = cur.dir === "older" ? q.lte("created_at", cur.createdAt) : q.gte("created_at", cur.createdAt);
    q = q.or(`created_at.${op}.${t},and(created_at.eq.${t},project_id.${op}.${p}),and(created_at.eq.${t},project_id.eq.${p},source_url.${op}.${u})`);
  }
  if (query.q) q = q.or(`assessment->>title.ilike.*${query.q}*,source_url.ilike.*${query.q}*`);
  if (query.status === "sent") q = q.eq("content_posts.publish_deliveries.status", "succeeded");
  else if (query.status === "failed") q = q.eq("content_posts.publish_deliveries.status", "failed");
  else if (query.status) {
    q = q.eq("content_posts.content_publish_requests.status", query.status);
    if (query.status === "pending") q = q.gt("content_posts.content_publish_requests.expires_at", new Date(now).toISOString());
  }

  const asc = cur?.dir === "newer"; // reading backwards: fetch the nearest newer rows, then flip to newest-first
  q = q.order("created_at", { ascending: asc }).order("project_id", { ascending: asc }).order("source_url", { ascending: asc });

  const { data, error } = await q.limit(NEWSROOM_PAGE_SIZE + 1);
  if (error || !data) throw new Error("newsroom_read_failed");
  const fetched = data as unknown as Record<string, unknown>[];
  const more = fetched.length > NEWSROOM_PAGE_SIZE;
  const pageItems = fetched.slice(0, NEWSROOM_PAGE_SIZE);
  if (asc) pageItems.reverse();

  const postIds = pageItems.flatMap((i) => (typeof i.post_id === "string" ? [i.post_id] : []));
  const urls = pageItems.map((i) => String(i.source_url));
  const eventKeys = pageItems.flatMap((i) => (typeof i.event_key === "string" ? [i.event_key] : []));
  const matchColumns = "id,source_url,decision,reasons,created_at,matched_event_key";

  const [requests, deliveries, byKey, ...byUrlChunks] = await Promise.all([
    postIds.length ? client.from("content_publish_requests").select("post_id,status,expires_at").eq("workspace_id", workspaceId).in("post_id", postIds).order("id").limit(PUBLICATION_BATCH_CAP + 1) : null,
    postIds.length ? client.from("publish_deliveries").select("post_id,status").eq("workspace_id", workspaceId).in("post_id", postIds).order("id").limit(PUBLICATION_BATCH_CAP + 1) : null,
    eventKeys.length ? client.from("sports_news_event_matches").select(matchColumns).eq("workspace_id", workspaceId).in("matched_event_key", eventKeys).order("created_at", { ascending: false }).order("id").limit(DEDUP_BATCH_CAP + 1) : null,
    ...chunkByEncodedLength(urls).map((chunk) =>
      client.from("sports_news_event_matches").select(matchColumns).eq("workspace_id", workspaceId).in("source_url", chunk).order("created_at", { ascending: false }).order("id").limit(DEDUP_BATCH_CAP + 1)),
  ]);
  for (const r of [requests, deliveries, byKey, ...byUrlChunks]) if (r?.error) throw new Error("newsroom_read_failed");

  const publicationComplete = (requests?.data?.length ?? 0) <= PUBLICATION_BATCH_CAP && (deliveries?.data?.length ?? 0) <= PUBLICATION_BATCH_CAP;
  const keyComplete = (byKey?.data?.length ?? 0) <= DEDUP_BATCH_CAP;
  const urlComplete = byUrlChunks.every((r) => (r?.data?.length ?? 0) <= DEDUP_BATCH_CAP);

  const reqBy = groupBy((requests?.data ?? []).slice(0, PUBLICATION_BATCH_CAP) as { post_id: string; status: string; expires_at: string }[], (r) => r.post_id);
  const delBy = groupBy((deliveries?.data ?? []).slice(0, PUBLICATION_BATCH_CAP) as { post_id: string; status: string }[], (r) => r.post_id);
  const matchesByKey = groupBy(((byKey?.data ?? []) as Match[]).slice(0, DEDUP_BATCH_CAP).filter((m) => m.matched_event_key), (m) => m.matched_event_key!);
  const matchesByUrl = groupBy(byUrlChunks.flatMap((r) => ((r?.data ?? []) as Match[]).slice(0, DEDUP_BATCH_CAP)), (m) => m.source_url);

  const rows = pageItems.map((i): NewsroomRow => {
    const a = asObject(i.assessment);
    const url = String(i.source_url), postId = typeof i.post_id === "string" ? i.post_id : null, eventKey = typeof i.event_key === "string" ? i.event_key : null;
    const all = sortDedup([
      ...(matchesByUrl.get(url) ?? []).map((m) => ({ decision: m.decision, source_url: m.source_url, created_at: m.created_at, reasons: parseReasonCodes(m.reasons), role: "this_item" as const })),
      ...(eventKey ? (matchesByKey.get(eventKey) ?? []) : []).filter((m) => m.source_url !== url).map((m) => ({ decision: m.decision, source_url: m.source_url, created_at: m.created_at, reasons: parseReasonCodes(m.reasons), role: "skipped_duplicate" as const })),
    ]);
    return {
      source_url: url, project_id: String(i.project_id), host: hostOf(url), title: typeof a.title === "string" && a.title.trim() ? a.title : url, score: Number(i.score),
      created_at: String(i.created_at), post_id: postId, has_image: i.has_image === true && postId !== null, event_key: eventKey,
      evidence: scoreEvidence(i.assessment), publication: postId ? publicationBadges(reqBy.get(postId) ?? [], delBy.get(postId) ?? [], now) : [],
      publicationComplete: postId ? publicationComplete : true,
      dedup: all.slice(0, DEDUP_SHOWN), dedupTotal: all.length, dedupComplete: urlComplete && (eventKey ? keyComplete : true),
    };
  });
  // The cursor row itself exists on the other side (it was on the page the reader came from), unless it was deleted meanwhile.
  return { rows, hasOlder: asc ? cur !== null : more, hasNewer: asc ? more : cur !== null, atFirstPage: cur === null };
}

function groupBy<T>(rows: T[], key: (row: T) => string): Map<string, T[]> {
  const map = new Map<string, T[]>();
  for (const row of rows) { const k = key(row); const list = map.get(k); if (list) list.push(row); else map.set(k, [row]); }
  return map;
}
