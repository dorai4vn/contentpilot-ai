import "server-only";

import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { guardMonitor } from "@/lib/sports-news/overview-model";
import { newsroomSources, NEWSROOM_SOURCES, type NewsroomSource } from "@/lib/sports-news/newsroom-query";
import { effectiveSources, listSources, readStored, type SourceListing } from "@/lib/sports-news/rss-sources";
import { parseMonitor, splitRuns, isStale, sourceRows, type MonitorRun, type SourceRow } from "@/lib/sports-news/monitor-view";
import { createClient } from "@/lib/supabase/server";

export type SourcesData = {
  /** FN12 target configured for this workspace (observed health can only exist then). */
  configured: boolean;
  /** Latest recorded RSS scan, or null when none / unreadable (never shown as healthy). */
  scan: { startedAt: string; finishedAt: string | null; rows: Map<string, SourceRow> } | null;
  readFailed: boolean;
  /** CP02.1: built-in + custom sources (optional so read-only/legacy callers keep working). */
  listing?: SourceListing[];
  /** Owner/Admin of a configured workspace whose source store could be read. Never true when the store is unavailable. */
  canManage?: boolean;
  /** The source store could not be read: only the 11 built-ins are shown and management is hidden. */
  storeUnavailable?: boolean;
};

/** Two bounded RPC reads (monitor + source list); no per-source queries, no network fetch of RSS. */
export async function loadSources(workspaceId: string, role?: string): Promise<SourcesData> {
  const target = sportsControlTarget(workspaceId);
  if (!target) return { configured: false, scan: null, readFailed: false, listing: listSources([]) };
  try {
    const client = await createClient();
    const [monitorResult, listed] = await Promise.all([
      client.rpc("get_sports_automation_monitor", { p_workspace_id: workspaceId, p_project_id: target.projectId }),
      client.rpc("list_sports_rss_sources", { p_workspace_id: workspaceId, p_project_id: target.projectId }),
    ]);
    const storeUnavailable = Boolean(listed.error);
    const stored = listed.error ? null : listed.data;
    const listing = listSources(stored ?? []);
    const extra = { listing, storeUnavailable, canManage: !storeUnavailable && (role === "owner" || role === "admin") };
    if (monitorResult.error) return { configured: true, scan: null, readFailed: true, ...extra };
    const monitor = guardMonitor(parseMonitor(monitorResult.data));
    if (!monitor) return { configured: true, scan: null, readFailed: true, ...extra };
    const run: MonitorRun | null = splitRuns(monitor).scan;
    if (!run) return { configured: true, scan: null, readFailed: false, ...extra };
    // Health is only what the recorded scan observed: rows are keyed by feed_key, so disabled/archived sources show a dash.
    const rows = new Map(sourceRows(run, isStale(run, monitor.server_now), effectiveSources(stored)).map((row) => [row.id, row]));
    return { configured: true, scan: { startedAt: run.started_at, finishedAt: run.finished_at, rows }, readFailed: false, ...extra };
  } catch {
    return { configured: true, scan: null, readFailed: true, listing: listSources([]), storeUnavailable: true, canManage: false };
  }
}

/**
 * Newsroom "Nguồn" filter options: every configured source of the workspace (built-in + custom, including disabled or
 * archived ones, whose earlier items are still stored). One bounded RPC read; falls back to the built-in catalogue.
 */
export async function loadNewsroomSources(workspaceId: string): Promise<NewsroomSource[]> {
  const target = sportsControlTarget(workspaceId);
  if (!target) return NEWSROOM_SOURCES;
  try {
    const client = await createClient();
    const listed = await client.rpc("list_sports_rss_sources", { p_workspace_id: workspaceId, p_project_id: target.projectId });
    if (listed.error) {
      console.warn("newsroom_sources_read_failed", { code: listed.error.code });
      return NEWSROOM_SOURCES;
    }
    // Same read as the RSS Sources tab (loadSources): listSources ignores malformed rows instead of dropping the whole list.
    const rows = Array.isArray(listed.data) ? listed.data : [];
    const strict = readStored(listed);
    if (strict.kind !== "stored") console.warn("newsroom_sources_strict_read", { kind: strict.kind, sample: rows.slice(0, 3).map((row) => Object.fromEntries(Object.entries(row).map(([k, v]) => [k, typeof v]))) });
    return newsroomSources(listSources(rows).map((row) => row.source));
  } catch (error) {
    console.warn("newsroom_sources_read_threw", { message: error instanceof Error ? error.message : "unknown" });
    return NEWSROOM_SOURCES;
  }
}
