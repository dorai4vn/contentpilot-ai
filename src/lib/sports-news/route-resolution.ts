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
/** Multi-channel P3b: every other enabled channel of the route project's HUB, any platform (design §3.3, §4.2). */
export type FanoutBinding = { binding: RouteBinding; token: string; platform: "telegram" | "discord" | "facebook" };
export type ResolvedRoute =
  | { mode: "legacy" }
  | { mode: "dynamic"; binding: RouteBinding; token: string; fanout: FanoutBinding[]; undecryptable: string[]; primaryPlatform?: FanoutBinding["platform"] };

const FANOUT_PAGE = 100;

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
  const fanout: FanoutBinding[] = [];
  const undecryptable: string[] = [];
  let primaryPlatform: FanoutBinding["platform"] | undefined;
  // Keyset pages: no channel count is assumed. A channel whose credential cannot be decrypted is skipped (E6), never fatal for the others.
  let after: string | null = null;
  for (;;) {
    const page: Awaited<ReturnType<typeof readFanoutPage>> = await readFanoutPage(client, config, after);
    if (page.error || !page.data) throw new Error("sports_route_fanout_unavailable");
    for (const f of page.data) {
      if (f.destination_id === row.destination_id) { primaryPlatform = f.platform; continue; }
      let fanToken = "";
      try {
        fanToken = decryptCredential(f.ciphertext, {
          workspaceId: config.workspaceId, hubId: f.hub_id, channelId: f.channel_id, version: f.credential_version,
        }, env);
      } catch { /* E6 below */ }
      if (!fanToken) { undecryptable.push(f.channel_id); continue; }
      fanout.push({
        token: fanToken, platform: f.platform,
        binding: { routeVersion: f.route_version, credentialVersion: f.credential_version, channelId: f.channel_id, destinationId: f.destination_id, targetRef: f.target_ref },
      });
    }
    if (page.data.length < FANOUT_PAGE) break;
    after = page.data[page.data.length - 1].channel_id;
  }
  return {
    mode: "dynamic", token, fanout, undecryptable, primaryPlatform,
    binding: {
      routeVersion: row.route_version, credentialVersion: row.credential_version, channelId: row.channel_id,
      destinationId: row.destination_id, targetRef: row.target_ref,
    },
  };
}

function readFanoutPage(client: Client, config: { workspaceId: string; projectId: string }, after: string | null) {
  return client.rpc("read_fanout_channel_credentials", {
    p_workspace_id: config.workspaceId, p_project_id: config.projectId, p_after_id: after, p_limit: FANOUT_PAGE,
  });
}

/** Destination id -> binding for the primary and every fan-out channel (null on the legacy route). */
export function routeBindings(route: ResolvedRoute): Record<string, RouteBinding> | null {
  if (route.mode !== "dynamic") return null;
  const map: Record<string, RouteBinding> = { [route.binding.destinationId]: route.binding };
  for (const f of route.fanout) map[f.binding.destinationId] = f.binding;
  return map;
}

/** The Telegram destination this run controls: the route's channel destination, or the legacy configured one. */
export function telegramTargetId(route: ResolvedRoute, legacyId: string | undefined) {
  return route.mode === "dynamic" ? route.binding.destinationId : legacyId;
}

/** Multi-channel P3c: every destination the auto path may send to this run, with its own platform, token and binding. */
export type AutoTarget = { destinationId: string; kind: FanoutBinding["platform"]; token: string; binding: RouteBinding | null };
export function autoTargets(route: ResolvedRoute, tokens: Record<string, string>, legacyId: string | undefined): AutoTarget[] {
  if (route.mode !== "dynamic") return legacyId && tokens[legacyId] ? [{ destinationId: legacyId, kind: "telegram", token: tokens[legacyId], binding: null }] : [];
  // Fail closed: a primary absent from the fan-out page (ineligible, platform unknown) is no auto target.
  const primary: AutoTarget[] = route.primaryPlatform
    ? [{ destinationId: route.binding.destinationId, kind: route.primaryPlatform, token: route.token, binding: route.binding }] : [];
  return [...primary, ...route.fanout.map((f) => ({ destinationId: f.binding.destinationId, kind: f.platform, token: f.token, binding: f.binding }))];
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
