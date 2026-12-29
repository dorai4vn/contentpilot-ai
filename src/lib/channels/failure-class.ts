import type { PublishOutcome } from "@/lib/publishing/adapter";

/**
 * Channel failure classes (docs/architecture/MULTI_CHANNEL_ROUTE_DESIGN.md §4.3). The worker reports E1–E3 to
 * `report_channel_failure`, which decides auto-disable (E1/E2 at once, E3 after repeated strikes). E4/E5 never disable a channel.
 * E6 (credential undecryptable) is raised by the worker itself, never by an adapter outcome.
 */
export type ChannelFailureClass = "E1" | "E2" | "E3" | "E4" | "E5" | "E6";

export function classifyChannelFailure(outcome: PublishOutcome): ChannelFailureClass | null {
  if (outcome.ok) return null;
  switch (outcome.code) {
    case "unauthorized":
      return "E1";
    case "rate_limited":
      return "E3";
    case "invalid_target":
      return "E2";
    case "content_rejected":
      // shortcut: only HTTP 404 is read as "target gone"; platform-specific codes (Telegram 400 "chat not found",
      // Discord 10003/50001, Facebook OAuth errors) are UNVERIFIED and stay per-post (E5) until checked against official docs.
      return outcome.status === 404 ? "E2" : "E5";
    case "not_applicable":
      return "E5";
    default:
      return "E4";
  }
}
