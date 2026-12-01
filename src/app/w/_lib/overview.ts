import "server-only";

import { cache } from "react";

import { countPublishRequests } from "@/lib/content/publish-requests";
import { parseAnalytics, parseMonitor } from "@/lib/sports-news/monitor-view";
import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { dubaiDayStartIso } from "@/lib/sports-news/overview-model";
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

  const [collected, pending, news, mode, monitor, analytics, events] = await Promise.all([
    settle(() => client.from("sports_news_items").select("id", { count: "exact", head: true }).eq("workspace_id", workspaceId).gte("created_at", since)),
    pendingApprovalCount(workspaceId),
    settle(() => recentFootballNews(workspaceId, 5)),
    target ? settle(() => client.rpc("get_sports_automation_mode", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
    target ? settle(() => client.rpc("get_sports_automation_monitor", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
    target ? settle(() => client.rpc("get_sports_publication_analytics", { p_workspace_id: workspaceId, p_project_id: target.projectId, p_days: 2 })) : null,
    target ? settle(() => client.rpc("list_sports_automation_events", { p_workspace_id: workspaceId, p_project_id: target.projectId })) : null,
  ]);

  const modeRow = mode && !mode.error ? mode.data?.[0] ?? null : null;
  return {
    fn12Configured: target !== null,
    collectedToday: collected && !collected.error ? collected.count ?? null : null,
    pending,
    news,
    modeRow: modeRow ? {
      mode: (modeRow.mode === "auto" || modeRow.mode === "semi" ? modeRow.mode : "off") as "off" | "semi" | "auto",
      lastScanAt: modeRow.last_scan_at ?? null, intervalHours: modeRow.scan_interval_hours, dailyQuota: modeRow.daily_quota, postsPerScan: modeRow.posts_per_scan,
    } : null,
    monitor: monitor && !monitor.error ? parseMonitor(monitor.data) : null,
    analytics: analytics && !analytics.error ? parseAnalytics(analytics.data) : null,
    events: events && !events.error ? (events.data ?? []).slice(0, 5) : null,
  };
}
