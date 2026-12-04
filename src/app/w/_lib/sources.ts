import "server-only";

import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { guardMonitor } from "@/lib/sports-news/overview-model";
import { parseMonitor, splitRuns, isStale, sourceRows, type MonitorRun, type SourceRow } from "@/lib/sports-news/monitor-view";
import { createClient } from "@/lib/supabase/server";

export type SourcesData = {
  /** FN12 target configured for this workspace (observed health can only exist then). */
  configured: boolean;
  /** Latest recorded RSS scan, or null when none / unreadable (never shown as healthy). */
  scan: { startedAt: string; finishedAt: string | null; rows: Map<string, SourceRow> } | null;
  readFailed: boolean;
};

/** One existing bounded RPC read (no per-source queries, no network fetch of RSS). */
export async function loadSources(workspaceId: string): Promise<SourcesData> {
  const target = sportsControlTarget(workspaceId);
  if (!target) return { configured: false, scan: null, readFailed: false };
  try {
    const client = await createClient();
    const { data, error } = await client.rpc("get_sports_automation_monitor", { p_workspace_id: workspaceId, p_project_id: target.projectId });
    if (error) return { configured: true, scan: null, readFailed: true };
    const monitor = guardMonitor(parseMonitor(data));
    if (!monitor) return { configured: true, scan: null, readFailed: true };
    const run: MonitorRun | null = splitRuns(monitor).scan;
    if (!run) return { configured: true, scan: null, readFailed: false };
    const rows = new Map(sourceRows(run, isStale(run, monitor.server_now)).map((row) => [row.id, row]));
    return { configured: true, scan: { startedAt: run.started_at, finishedAt: run.finished_at, rows }, readFailed: false };
  } catch {
    return { configured: true, scan: null, readFailed: true };
  }
}
