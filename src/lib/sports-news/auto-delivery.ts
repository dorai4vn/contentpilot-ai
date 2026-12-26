import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";
import { getPublisher } from "@/lib/publishing/registry";
import { PublisherSecret } from "@/lib/publishing/types";
import { requireRssImage } from "./image-gate";
import { publishedToday } from "./publication-day";
import { assertAutomationNotOff, readAutomationMode } from "./automation-mode";
import { permitsTemporaryAutoPublish } from "./temporary-auto-publish";
import { revalidateRouteSend, type RouteBinding } from "./route-resolution";
import { classifyChannelFailure } from "@/lib/channels/failure-class";

type Client = SupabaseClient<Database>;
type Destination = { workspaceId: string; projectId: string; destinationId: string };
/** Multi-channel P3c: the destination's platform; legacy callers omit it (the legacy destination is Telegram). */
type AutoTarget = Destination & { kind?: "telegram" | "discord" | "facebook" };

function argsFor(target: Destination) {
  return { p_workspace_id: target.workspaceId, p_project_id: target.projectId, p_destination_id: target.destinationId };
}

export async function getTemporaryAutoWindow(client: Client, target: Destination) {
  const { data, error } = await client.rpc("get_sports_auto_publish_window", argsFor(target));
  if (error) throw new Error("sports_auto_window_read_failed");
  return data[0] ?? null;
}

/** FN12-D: the single measured fate of one attempted draft (mutually exclusive). A throw before any of these = unknown/pending. */
export type AutoSendOutcome = "delivered" | "delivery_failed" | "image_rejected" | "claim_denied";

export async function sendTemporarySportsPost(client: Client, target: AutoTarget, token: string, post: {
  id: string; title: string; body: string; publishedAt: number;
}, onOutcome?: (outcome: AutoSendOutcome) => void, binding: RouteBinding | null = null) {
  const note = (outcome: AutoSendOutcome) => { try { onOutcome?.(outcome); } catch { /* observability never affects delivery */ } };
  // Prepare bytes before reserving the send so a failed crop can still go through human review.
  await assertAutomationNotOff(client, target.workspaceId, target.projectId);
  const gate = await requireRssImage(client, post.id, 1, target.workspaceId);
  if (!gate.ok) {
    // FN11-B: no image / crop failure => no claim, no send, never text-only. FN11-B2: structured, deduplicated skip log.
    await client.rpc("record_sports_image_skip", {
      ...argsFor(target), p_post_id: post.id, p_post_version: 1, p_stage: "app_gate", p_reason: gate.code,
    }).then(() => undefined, () => undefined);
    note("image_rejected");
    return false;
  }
  const image = gate.image;
  const { data, error } = await client.rpc("claim_sports_auto_publish", {
    ...argsFor(target), p_post_id: post.id,
  });
  if (error) throw new Error("sports_auto_claim_failed");
  const lease = data[0];
  if (!lease) { note("claim_denied"); return false; }

  const now = Date.now();
  const kind = target.kind ?? "telegram";
  const window = { ...target, startsAt: lease.starts_at, endsAt: lease.ends_at, persistent: lease.persistent };
  const allowed = permitsTemporaryAutoPublish(window, {
    ...target, kind, source: "rss", createdAt: Date.parse(lease.created_at),
    publishedAt: post.publishedAt, testMode: false,
  }, now) && publishedToday(post.publishedAt, now) && (lease.ends_at === null || now + 15_000 < Date.parse(lease.ends_at));

  // Final checkpoint before the external call. The lease is already reserved, so an Off switch here is
  // reported as an unsent, failed outcome (never a duplicate-able send).
  const off = allowed && await readAutomationMode(client, target.workspaceId, target.projectId) === "off";
  // CP04.1: route/version/channel/credential/mode revalidated in the database right before the external call (fail closed).
  const routeState = allowed && !off ? await revalidateRouteSend(client, target.workspaceId, target.destinationId, binding) : "ok";
  const publisher = getPublisher(kind);
  const published = allowed && !off && routeState === "ok" ? await publisher.publish(publisher.render({
    postId: post.id, postVersion: 1, title: post.title, body: post.body, image,
  }), {
    targetRef: lease.target_ref, credentials: new PublisherSecret(token), idempotencyKey: `rss-auto:${lease.id}`,
  }) : null;
  const result = published ?? { ok: false as const, code: off ? "automation_off" : routeState !== "ok" ? routeState : "window_expired" };

  // D3: channel-level failures may auto-disable the channel (dynamic route only); best effort, never blocks the finish.
  const failure = binding && published ? classifyChannelFailure(published) : null;
  if (binding && (failure === "E1" || failure === "E2" || failure === "E3")) {
    await client.rpc("report_channel_failure", {
      p_workspace_id: target.workspaceId, p_channel_id: binding.channelId, p_class: failure, p_code: published?.ok === false ? published.code : "",
    }).then(() => undefined, () => undefined);
  }
  const finish = await client.rpc("finish_sports_auto_publish", {
    p_workspace_id: target.workspaceId, p_id: lease.id,
    p_external_id: result.ok ? result.externalId : null, p_error_code: result.ok ? null : result.code,
  });
  if (finish.error || !finish.data) throw new Error("sports_auto_finish_failed");
  note(result.ok ? "delivered" : "delivery_failed");
  return result.ok;
}
