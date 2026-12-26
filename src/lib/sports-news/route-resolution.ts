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
/** Multi-channel P3d: one usable channel of the HUB (any platform). Every channel is equal; there is no primary. */
export type FanoutBinding = { binding: RouteBinding; token: string; platform: "telegram" | "discord" | "facebook" };
export type ResolvedRoute =
  | { mode: "legacy" }
  | { mode: "dynamic"; channels: FanoutBinding[]; undecryptable: string[] };

const FANOUT_PAGE = 100;

/**
 * Resolves the delivery route for this run. Legacy (default, no row) => unchanged behaviour. Dynamic => every usable channel of the HUB,
 * each with its own credential decrypted here with CHANNEL_CREDENTIAL_KEY from the scoped worker RPC (keyset pages, no count assumed).
 * A channel whose credential cannot be decrypted is skipped (E6) without affecting the others. No usable channel at all THROWS
 * (fail closed): there is never a fallback to the legacy ENV token, destination or the review-bot token.
 */
export async function resolveDeliveryRoute(
  client: Client, config: { workspaceId: string; projectId: string }, env: Record<string, string | undefined> = process.env,
): Promise<ResolvedRoute> {
  const route = await client.rpc("get_sports_delivery_route", { p_workspace_id: config.workspaceId, p_project_id: config.projectId });
  if (route.error || !route.data) throw new Error("sports_route_read_failed");
  if (route.data[0]?.route !== "dynamic") return { mode: "legacy" };
  const channels: FanoutBinding[] = [];
  const undecryptable: string[] = [];
  let after: string | null = null;
  for (;;) {
    const page: Awaited<ReturnType<typeof readFanoutPage>> = await readFanoutPage(client, config, after);
    if (page.error || !page.data) throw new Error("sports_route_fanout_unavailable");
    for (const f of page.data) {
      let token = "";
      try {
        token = decryptCredential(f.ciphertext, {
          workspaceId: config.workspaceId, hubId: f.hub_id, channelId: f.channel_id, version: f.credential_version,
        }, env);
      } catch { /* E6 below */ }
      if (!token) { undecryptable.push(f.channel_id); continue; }
      channels.push({
        token, platform: f.platform,
        binding: { routeVersion: f.route_version, credentialVersion: f.credential_version, channelId: f.channel_id, destinationId: f.destination_id, targetRef: f.target_ref },
      });
    }
    if (page.data.length < FANOUT_PAGE) break;
    after = page.data[page.data.length - 1].channel_id;
  }
  if (!channels.length) throw new Error(undecryptable.length ? "sports_route_credential_undecryptable" : "sports_route_credential_unavailable");
  return { mode: "dynamic", channels, undecryptable };
}

function readFanoutPage(client: Client, config: { workspaceId: string; projectId: string }, after: string | null) {
  return client.rpc("read_fanout_channel_credentials", {
    p_workspace_id: config.workspaceId, p_project_id: config.projectId, p_after_id: after, p_limit: FANOUT_PAGE,
  });
}

/** Destination id -> binding for every usable channel (null on the legacy route). */
export function routeBindings(route: ResolvedRoute): Record<string, RouteBinding> | null {
  if (route.mode !== "dynamic") return null;
  return Object.fromEntries(route.channels.map((c) => [c.binding.destinationId, c.binding]));
}

/** The single destination of a test-date run: the first usable channel (by channel id) on the dynamic route, else the legacy one. */
export function telegramTargetId(route: ResolvedRoute, legacyId: string | undefined) {
  return route.mode === "dynamic" ? route.channels[0].binding.destinationId : legacyId;
}

/** Multi-channel P3c/P3d: every destination the auto path may send to this run, with its own platform, token and binding. */
export type AutoTarget = { destinationId: string; kind: FanoutBinding["platform"]; token: string; binding: RouteBinding | null };
export function autoTargets(route: ResolvedRoute, tokens: Record<string, string>, legacyId: string | undefined): AutoTarget[] {
  if (route.mode !== "dynamic") return legacyId && tokens[legacyId] ? [{ destinationId: legacyId, kind: "telegram", token: tokens[legacyId], binding: null }] : [];
  return route.channels.map((c) => ({ destinationId: c.binding.destinationId, kind: c.platform, token: c.token, binding: c.binding }));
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
