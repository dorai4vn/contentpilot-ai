import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";

import type { Database } from "@/types/database";

const uuid = z.uuid();

export function sportsControlTarget(workspaceId: string) {
  const configuredWorkspace = uuid.safeParse(process.env.SPORTS_NEWS_WORKSPACE_ID);
  const project = uuid.safeParse(process.env.SPORTS_NEWS_PROJECT_ID);
  const destination = uuid.safeParse(process.env.SPORTS_NEWS_TELEGRAM_DESTINATION_ID);
  if (!configuredWorkspace.success || configuredWorkspace.data !== workspaceId ||
      !project.success || !destination.success) return null;
  return { workspaceId, projectId: project.data, destinationId: destination.data };
}

/**
 * CP04.1: route-aware control target. Legacy (default / no route row) => exactly the ENV target. Dynamic => same workspace/project but the
 * destination of the selected Social Channel. Any read problem returns null (fail closed): it never falls back to the legacy destination
 * while a dynamic route may be active.
 */
export async function resolveRoutedTarget(client: SupabaseClient<Database>, workspaceId: string) {
  const base = sportsControlTarget(workspaceId);
  if (!base) return null;
  const route = await client.rpc("get_sports_delivery_route", { p_workspace_id: base.workspaceId, p_project_id: base.projectId });
  if (route.error || !route.data) return null;
  const row = route.data[0];
  if (!row || row.route !== "dynamic") return { ...base, route: "legacy" as const, channelId: null as string | null };
  if (!row.channel_id) return null;
  const destination = await client.from("publishing_destinations").select("id").eq("workspace_id", workspaceId).eq("channel_id", row.channel_id).maybeSingle();
  if (destination.error || !destination.data) return null;
  return { ...base, destinationId: destination.data.id, route: "dynamic" as const, channelId: row.channel_id as string | null };
}
