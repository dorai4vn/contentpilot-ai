import "server-only";

import { cache } from "react";

import { countPublishRequests } from "@/lib/content/publish-requests";
import { parseAnalytics, parseMonitor } from "@/lib/sports-news/monitor-view";
import { readStored, summarizeSources } from "@/lib/sports-news/rss-sources";
import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { dubaiDayStartIso, guardAnalytics, guardMonitor, parseMode } from "@/lib/sports-news/overview-model";
import { createClient } from "@/lib/supabase/server";

import { recentFootballNews } from "./football-news";

/** Pending approval count, memoised per request (the shell badge and the Overview share one query set). */
export const pendingApprovalCount = cache(async (workspaceId: string): Promise<number | null> => {
  try {
    return (await countPublishRequests({ workspaceId })).pending;
  } catch {
    return null;
  }
});

/**
 * Read-only data for the Operations Overview. Every query runs as the user (RLS) and is bounded; there are no
 * per-row queries. A failed source becomes `null` (unknown) and never breaks the page or turns into 0.
 */
export async function loadOverview(workspaceId: string) {
  const client = await createClient();
  const target = sportsControlTarget(workspaceId);
  const since = dubaiDayStartIso(Date.now());

  const settle = async <T,>(run: () => PromiseLike<T>): Promise<T | null> => {
    try { return await run(); } catch { return null; }
  };

  const [collected, pending, news, mode, monitor, analytics, events, sourceList] = await Promise.all([
    settle(() => client.from("sports_news_items").select("id", { count: "exact", head: true }).eq("workspace_id", workspaceId).gte("created_at", since)),
    pendingApprovalCount(workspaceId),
    settle(() => recentFootballNews(workspaceId, 5)),
    target ? settle(() => client.rpc("get_sports_automation_mode", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
    target ? settle(() => client.rpc("get_sports_automation_monitor", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
    target ? settle(() => client.rpc("get_sports_publication_analytics", { p_workspace_id: workspaceId, p_project_id: target.projectId, p_days: 2 })) : null,
    target ? settle(() => client.rpc("list_sports_automation_events", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
    // one bounded RPC (no per-source query): the configured sources, so counts/labels reflect the real configuration
    target ? settle(() => client.rpc("list_sports_rss_sources", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
  ]);

  // An unexpected/missing mode value is unknown (null), never silently "off".
  const modeRaw = mode && !mode.error ? mode.data?.[0] ?? null : null;
  const parsedMode = modeRaw ? parseMode(modeRaw.mode) : null;
  const modeRow = modeRaw && parsedMode ? {
    mode: parsedMode, lastScanAt: modeRaw.last_scan_at ?? null, intervalHours: modeRaw.scan_interval_hours, dailyQuota: modeRaw.daily_quota, postsPerScan: modeRaw.posts_per_scan,
  } : null;
  return {
    fn12Configured: target !== null,
    sources: target ? summarizeSources(readStored(sourceList)) : null,
    collectedToday: collected && !collected.error ? collected.count ?? null : null,
    pending,
    news,
    modeRow,
    monitor: monitor && !monitor.error ? guardMonitor(parseMonitor(monitor.data)) : null,
    analytics: analytics && !analytics.error ? guardAnalytics(parseAnalytics(analytics.data)) : null,
    events: events && !events.error ? (events.data ?? []).slice(0, 5) : null,
  };
}
