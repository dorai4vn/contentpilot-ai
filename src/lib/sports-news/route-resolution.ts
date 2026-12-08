import "server-only";

import { decryptCredential } from "@/lib/channels/crypto";
import type { Database } from "@/types/database";
import type { SupabaseClient } from "@supabase/supabase-js";

type Client = SupabaseClient<Database>;

/** What the worker is bound to for one run when the Football News Telegram route is a Social Channel (CP04.1). */
export type RouteBinding = {
  routeVersion: number;
  credentialVersion: number;
  channelId: string;
  destinationId: string;
  targetRef: string;
};
export type ResolvedRoute = { mode: "legacy" } | { mode: "dynamic"; binding: RouteBinding; token: string };

/**
 * Resolves the delivery route for this run. Legacy (default, no row) => unchanged behaviour. Dynamic => the ONLY token is the selected
 * channel's credential, decrypted here with CHANNEL_CREDENTIAL_KEY from the scoped worker RPC. Every failure THROWS (fail closed):
 * there is never a fallback to the legacy ENV token, destination or the review-bot token.
 */
export async function resolveDeliveryRoute(
  client: Client, config: { workspaceId: string; projectId: string }, env: Record<string, string | undefined> = process.env,
): Promise<ResolvedRoute> {
  const route = await client.rpc("get_sports_delivery_route", { p_workspace_id: config.workspaceId, p_project_id: config.projectId });
  if (route.error || !route.data) throw new Error("sports_route_read_failed");
  if (route.data[0]?.route !== "dynamic") return { mode: "legacy" };
  const credential = await client.rpc("read_route_channel_credential", { p_workspace_id: config.workspaceId, p_project_id: config.projectId });
  const row = credential.data?.[0];
  if (credential.error || !row) throw new Error("sports_route_credential_unavailable");
  let token: string;
  try {
    token = decryptCredential(row.ciphertext, {
      workspaceId: config.workspaceId, hubId: row.hub_id, channelId: row.channel_id, version: row.credential_version,
    }, env);
  } catch {
    throw new Error("sports_route_credential_undecryptable");
  }
  if (!token) throw new Error("sports_route_credential_undecryptable");
  return {
    mode: "dynamic", token,
    binding: {
      routeVersion: row.route_version, credentialVersion: row.credential_version, channelId: row.channel_id,
      destinationId: row.destination_id, targetRef: row.target_ref,
    },
  };
}

/** The Telegram destination this run controls: the route's channel destination, or the legacy configured one. */
export function telegramTargetId(route: ResolvedRoute, legacyId: string | undefined) {
  return route.mode === "dynamic" ? route.binding.destinationId : legacyId;
}

/**
 * Immediately-before-send revalidation (route, version, mode/stop, channel, credential, destination) in the database. Returns "ok" or a
 * fixed reason code. Any error is a refusal. Legacy runs (binding null) need no call: the legacy route cannot be switched while any
 * delivery is outstanding, and a switch requires Off.
 */
export async function revalidateRouteSend(
  client: Client, workspaceId: string, destinationId: string, binding: RouteBinding | null,
): Promise<string> {
  if (!binding || binding.destinationId !== destinationId) return "ok";
  const { data, error } = await client.rpc("revalidate_route_send", {
    p_workspace_id: workspaceId, p_destination_id: destinationId,
    p_route_version: binding.routeVersion, p_credential_version: binding.credentialVersion,
  });
  if (error || typeof data !== "string") return "route_revalidation_failed";
  return /^[a-z][a-z0-9_]{0,39}$/.test(data) ? data : "route_revalidation_failed";
}
