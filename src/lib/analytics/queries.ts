import "server-only";

import { dubaiDate } from "@/lib/sports-news/publication-day";
import { createClient } from "@/lib/supabase/server";
import { type AnalyticsFilters, type DeliveryAnalytics, deliveryAnalyticsSchema } from "@/lib/validation/analytics";

/** Request-time Dubai calendar day, read at the server data boundary (after the authenticated workspace is loaded). */
export function getAnalyticsRequestDay(): string {
  return dubaiDate(Date.now());
}

/**
 * CP09 (#183) read layer: ONE call to the SELECT-only RPC cp09_delivery_analytics as the signed-in user (no service role, no fan-out).
 * The database re-checks the HUB role (manager/viewer) and that a channel filter belongs to (workspace, hub). The payload is validated at runtime;
 * any RPC error or malformed/inconsistent payload throws a generic error (never a DB message, never a partial render).
 */
export async function getDeliveryAnalytics(workspaceId: string, hubId: string, f: AnalyticsFilters): Promise<DeliveryAnalytics> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("cp09_delivery_analytics", {
    p_workspace_id: workspaceId, p_hub_id: hubId, p_from: f.from, p_to: f.to, p_platform: f.platform, p_channel_id: f.channel, p_page: f.page,
  });
  if (error) throw new Error("Could not load analytics");
  const parsed = deliveryAnalyticsSchema.safeParse(data);
  const p = parsed.success ? parsed.data : null;
  // The echoed window/scope must be the requested one (never show data for a different scope than the filters claim).
  if (!p || p.from !== f.from || p.to !== f.to || p.coverage.scope.hub_id !== hubId || p.coverage.scope.platform !== f.platform || p.coverage.scope.channel_id !== f.channel || p.by_channel.page !== f.page) throw new Error("Could not load analytics");
  return p;
}
