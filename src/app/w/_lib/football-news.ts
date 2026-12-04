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
  source_url: string; host: string; title: string; score: number; created_at: string;
  post_id: string | null; has_image: boolean; event_key: string | null;
  evidence: ScoreEvidence | null; publication: PublicationBadge[]; dedup: DedupEntry[];
};
export type NewsroomPage = { rows: NewsroomRow[]; hasNext: boolean; page: number };

const LIST_COLUMNS = "source_url,project_id,score,has_image,assessment,created_at,post_id,event_key";
const hostOf = (url: string) => { try { return new URL(url).hostname; } catch { return "—"; } };
const asObject = (v: unknown): Record<string, unknown> => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {});

/**
 * One page of the Newsroom, newest first (or by score), deterministic: the order always ends with the primary key.
 * Never selects `image_base64` (only the generated `has_image` flag). Page size + 1 rows tell whether a next page exists
 * without a COUNT. Publication state and dedup history for the page are read with ONE batched query each (no N+1).
 * RLS applies (user client). Throws a generic error on any read failure.
 */
export async function listNewsroom(workspaceId: string, query: NewsroomQuery, now = Date.now()): Promise<NewsroomPage> {
  // Untyped: the nested-embed filters below are not representable by the hand-written Database type.
  const client = (await createClient()) as unknown as SupabaseClient;
  const embed = query.status === null ? "" : query.status === "sent" || query.status === "failed"
    ? ",content_posts!inner(publish_deliveries!inner(status))" : ",content_posts!inner(content_publish_requests!inner(status,expires_at))";
  let q = client.from("sports_news_items").select(LIST_COLUMNS + embed).eq("workspace_id", workspaceId);

  if (query.source) { const s = NEWSROOM_SOURCES.find((x) => x.host === query.source); if (s) q = q.like("source_url", `${s.origin}/%`); }
  if (query.fromInstant) q = q.gte("created_at", query.fromInstant);
  if (query.toInstant) q = q.lt("created_at", query.toInstant);
  if (query.minScore !== null) q = q.gte("score", query.minScore);
  if (query.maxScore !== null) q = q.lte("score", query.maxScore);
  if (query.q) q = q.or(`assessment->>title.ilike.*${query.q}*,source_url.ilike.*${query.q}*`);
  if (query.status === "sent") q = q.eq("content_posts.publish_deliveries.status", "succeeded");
  else if (query.status === "failed") q = q.eq("content_posts.publish_deliveries.status", "failed");
  else if (query.status) {
    q = q.eq("content_posts.content_publish_requests.status", query.status);
    if (query.status === "pending") q = q.gt("content_posts.content_publish_requests.expires_at", new Date(now).toISOString());
  }

  q = query.sort === "score"
    ? q.order("score", { ascending: false }).order("created_at", { ascending: false })
    : q.order("created_at", { ascending: false });
  q = q.order("project_id", { ascending: false }).order("source_url", { ascending: false });

  const offset = (query.page - 1) * NEWSROOM_PAGE_SIZE;
  const { data, error } = await q.range(offset, offset + NEWSROOM_PAGE_SIZE);
  if (error || !data) throw new Error("newsroom_read_failed");
  const items = data as unknown as Record<string, unknown>[];
  const pageItems = items.slice(0, NEWSROOM_PAGE_SIZE);

  const postIds = pageItems.flatMap((i) => (typeof i.post_id === "string" ? [i.post_id] : []));
  const urls = pageItems.map((i) => String(i.source_url));
  const eventKeys = pageItems.flatMap((i) => (typeof i.event_key === "string" ? [i.event_key] : []));

  const [requests, deliveries, byKey, byUrl] = await Promise.all([
    postIds.length ? client.from("content_publish_requests").select("post_id,status,expires_at").eq("workspace_id", workspaceId).in("post_id", postIds).limit(500) : null,
    postIds.length ? client.from("publish_deliveries").select("post_id,status").eq("workspace_id", workspaceId).in("post_id", postIds).limit(500) : null,
    eventKeys.length ? client.from("sports_news_event_matches").select("source_url,decision,reasons,created_at,matched_event_key").eq("workspace_id", workspaceId).in("matched_event_key", eventKeys).order("created_at", { ascending: false }).limit(200) : null,
    pageItems.length ? client.from("sports_news_event_matches").select("source_url,decision,reasons,created_at,matched_event_key").eq("workspace_id", workspaceId).in("source_url", urls).limit(200) : null,
  ]);
  for (const r of [requests, deliveries, byKey, byUrl]) if (r?.error) throw new Error("newsroom_read_failed");

  const reqBy = groupBy((requests?.data ?? []) as { post_id: string; status: string; expires_at: string }[], (r) => r.post_id);
  const delBy = groupBy((deliveries?.data ?? []) as { post_id: string; status: string }[], (r) => r.post_id);
  type Match = { source_url: string; decision: "duplicate" | "follow_up"; reasons: unknown; created_at: string; matched_event_key: string | null };
  const matchesByKey = groupBy(((byKey?.data ?? []) as Match[]).filter((m) => m.matched_event_key), (m) => m.matched_event_key!);
  const matchesByUrl = groupBy((byUrl?.data ?? []) as Match[], (m) => m.source_url);

  const rows = pageItems.map((i): NewsroomRow => {
    const a = asObject(i.assessment);
    const url = String(i.source_url), postId = typeof i.post_id === "string" ? i.post_id : null, eventKey = typeof i.event_key === "string" ? i.event_key : null;
    const dedup: DedupEntry[] = [
      ...(matchesByUrl.get(url) ?? []).map((m) => ({ decision: m.decision, source_url: m.source_url, created_at: m.created_at, reasons: parseReasonCodes(m.reasons), role: "this_item" as const })),
      ...(eventKey ? (matchesByKey.get(eventKey) ?? []) : []).filter((m) => m.source_url !== url).map((m) => ({ decision: m.decision, source_url: m.source_url, created_at: m.created_at, reasons: parseReasonCodes(m.reasons), role: "skipped_duplicate" as const })),
    ].slice(0, 5);
    return {
      source_url: url, host: hostOf(url), title: typeof a.title === "string" && a.title.trim() ? a.title : url, score: Number(i.score),
      created_at: String(i.created_at), post_id: postId, has_image: i.has_image === true && postId !== null, event_key: eventKey,
      evidence: scoreEvidence(i.assessment), publication: postId ? publicationBadges(reqBy.get(postId) ?? [], delBy.get(postId) ?? [], now) : [], dedup,
    };
  });
  return { rows, hasNext: items.length > NEWSROOM_PAGE_SIZE, page: query.page };
}

function groupBy<T>(rows: T[], key: (row: T) => string): Map<string, T[]> {
  const map = new Map<string, T[]>();
  for (const row of rows) { const k = key(row); const list = map.get(k); if (list) list.push(row); else map.set(k, [row]); }
  return map;
}
