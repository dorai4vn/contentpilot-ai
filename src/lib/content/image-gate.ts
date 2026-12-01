import "server-only";

import { contentClient } from "@/lib/content/client";
import {
  type ImageGate,
  type ImageGateItem,
  parseImageGateRows,
  UNKNOWN_GATE,
} from "@/lib/content/image-gate-status";
import { listPublishingDestinations } from "@/lib/publishing/destinations";

/**
 * FN12-R2.1 — read-only image-gate status of publish requests, from the database RPC
 * get_publish_request_image_gates (migration 20261201090000). It only READS; the delivery gate itself
 * (rss_image_ok in claim_social_deliveries / claim_sports_auto_publish) is unchanged and stays authoritative.
 * Every failure (RPC error, missing row, mismatched ids) yields "unknown" — never "ok".
 */

const RPC_BATCH = 30;

export type ImageGateInput = { requestId: string; postVersion: number; destinationId: string };

/** Gate status of each request (keyed by request id); never throws: a read failure is "unknown". */
export async function listImageGates(
  workspaceId: string,
  inputs: ImageGateInput[],
): Promise<Map<string, ImageGate>> {
  const result = new Map<string, ImageGate>(inputs.map((i) => [i.requestId, UNKNOWN_GATE]));
  if (inputs.length === 0) return result;
  try {
    const { supabase } = await contentClient();
    for (let at = 0; at < inputs.length; at += RPC_BATCH) {
      const items: ImageGateItem[] = inputs.slice(at, at + RPC_BATCH).map((i) => ({
        request_id: i.requestId,
        post_version: i.postVersion,
        destination_id: i.destinationId,
      }));
      const { data, error } = await supabase.rpc("get_publish_request_image_gates", {
        p_workspace_id: workspaceId,
        p_items: items,
      });
      if (error) continue; // stays unknown for this batch
      for (const [id, gate] of parseImageGateRows(data)) result.set(id, gate);
    }
  } catch {
    // Unknown stays unknown; the caller fails closed for external destinations.
  }
  return result;
}

/** Ids of the workspace's external (non-internal) destinations; null when they cannot be read (caller fails closed). */
export async function externalDestinationIds(workspaceId: string): Promise<Set<string> | null> {
  try {
    const destinations = await listPublishingDestinations({ workspaceId, includeDisabled: true });
    return new Set(destinations.filter((d) => d.kind !== "internal").map((d) => d.id));
  } catch {
    return null;
  }
}
