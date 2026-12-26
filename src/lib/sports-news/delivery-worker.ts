import "server-only";

/**
 * Lightweight approved-delivery worker (P0 import boundary, storage audit #59). Everything the post-approval
 * dispatch and the delivery-only cron mode need lives here: config, claim/lease, time budget, image gate and
 * the temporary auto-publish window. It must NOT import the scan pipeline (RSS, LLM editor, image acquisition/
 * sharp), so server actions and approval pages do not bundle them. `worker.ts` re-exports it.
 * The logic below was moved verbatim from worker.ts; only `export` keywords were added.
 */
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";

import { getSupabaseEnv } from "@/lib/env";
import { AGENT_ACTOR_HEADER } from "@/lib/supabase/server";
import { getPublisher } from "@/lib/publishing/registry";
import { PublisherSecret } from "@/lib/publishing/types";
import type { Database } from "@/types/database";
import { readAutomationMode } from "./automation-mode";
import { getTemporaryAutoWindow } from "./auto-delivery";
import { requireRssImage } from "./image-gate";
import { readSportsPhoto } from "./photo-snapshot";
import { createRunObserver, noopObserver } from "./run-monitor";
import { readReviewNoticeConfig } from "./review-notices";
import { sportsArticleIsCurrent } from "./publication-day";
import { classifyChannelFailure } from "@/lib/channels/failure-class";
import { autoTargets, resolveDeliveryRoute, revalidateRouteSend, routeBindings, telegramTargetId, type ResolvedRoute, type RouteBinding } from "./route-resolution";

const configSchema = z.object({
  workspaceId: z.uuid(),
  projectId: z.uuid(),
  email: z.email(),
  password: z.string().min(1),
  threshold: z.coerce.number().min(0).max(10),
  telegramDestinationId: z.uuid().optional(),
  tokens: z.record(z.uuid(), z.string().trim().min(1).regex(/^[!-~]+$/))
    .refine((tokens) => Object.keys(tokens).length <= 12),
});

export type Config = z.infer<typeof configSchema>;
export type Client = SupabaseClient<Database>;

export function readSportsNewsConfig(): Config {
  return configSchema.parse({
    workspaceId: process.env.SPORTS_NEWS_WORKSPACE_ID,
    projectId: process.env.SPORTS_NEWS_PROJECT_ID,
    email: process.env.SPORTS_NEWS_WORKER_EMAIL,
    password: process.env.SPORTS_NEWS_WORKER_PASSWORD,
    telegramDestinationId: process.env.SPORTS_NEWS_TELEGRAM_DESTINATION_ID?.trim() || undefined,
    threshold: process.env.SPORTS_NEWS_MIN_SCORE?.trim() || "8",
    tokens: JSON.parse(process.env.SPORTS_NEWS_SOCIAL_TOKENS || "{}"),
  });
}

/** The claim RPC hands out at most this many rows per call (see claim_social_deliveries). */
export const DELIVERY_CLAIM_BATCH = 6;
/** Delivery-only runs: bounded rounds and wall-clock so one request can never run away. */
export const DELIVERY_MAX_ROUNDS = 5;
export const DELIVERY_TIME_BUDGET_MS = 100_000;
/** Post-approval dispatch runs inside the server action's function (after()), so it gets a much smaller budget. */
export const DISPATCH_TIME_BUDGET_MS = 40_000;

/** Multi-channel P3b: bindings maps each route destination (primary and fan-out) to its route/credential versions; null = legacy. */
export async function sendApproved(client: Client, config: Config, tokens: Config["tokens"], bindings: Record<string, RouteBinding> | null = null) {
  const destinations = Object.keys(tokens);
  if (!destinations.length) return { claimed: 0, delivered: 0, deliveryFailures: 0, staleSkipped: 0 };
  const { data, error } = await client.rpc("claim_social_deliveries", {
    p_workspace_id: config.workspaceId,
    p_destinations: destinations,
  });
  if (error) throw new Error("sports_news_claim_failed");

  const results = await Promise.allSettled(data.map(async (delivery) => {
    const article = await client.from("sports_news_items").select("assessment")
      .eq("workspace_id", config.workspaceId).eq("post_id", delivery.post_id).maybeSingle();
    if (article.error) throw new Error("sports_news_assessment_read_failed");
    const adapter = getPublisher(delivery.kind);
    // FN11-B: an RSS sports post (it has a sports_news_items row) is never delivered without a valid image.
    // Manual non-RSS content (no row) keeps its existing workflow. Applies to approved, retried and legacy queued rows.
    const isRss = article.data !== null;
    const gate = isRss ? await requireRssImage(client, delivery.post_id, delivery.post_version, config.workspaceId) : null;
    const stale = article.data !== null && !sportsArticleIsCurrent(article.data.assessment);
    let outcome: { ok: true; externalId: string | null } | { ok: false; code: string };
    const binding = bindings?.[delivery.destination_id] ?? null;
    // CP04.1: a channel-route delivery is revalidated (route, version, mode/stop, channel, credential) right before the external call.
    const routeState = stale || (gate && !gate.ok) ? "ok" : await revalidateRouteSend(client, config.workspaceId, delivery.destination_id, binding);
    if (stale) outcome = { ok: false, code: "stale_article" };
    else if (routeState !== "ok") outcome = { ok: false, code: routeState };
    else if (binding && delivery.target_ref !== binding.targetRef) {
      outcome = { ok: false, code: "route_target_mismatch" };
    }
    else if (gate && !gate.ok) {
      outcome = { ok: false, code: gate.code };
      // FN11-B2: bounded structured skip log (code only, deduplicated by the database). Never blocks the finish below.
      await client.rpc("record_sports_image_skip", {
        p_workspace_id: config.workspaceId, p_project_id: config.projectId, p_post_id: delivery.post_id,
        p_post_version: delivery.post_version, p_destination_id: delivery.destination_id, p_stage: "app_gate", p_reason: gate.code,
      }).then(() => undefined, () => undefined);
    }
    else {
      const image = gate?.ok ? gate.image : await readSportsPhoto(client, delivery.post_id, delivery.post_version).catch(() => null);
      const published = await adapter.publish(adapter.render({
        postId: delivery.post_id, postVersion: delivery.post_version, title: delivery.title, body: delivery.body,
        ...(image ? { image } : {}),
      }), {
        credentials: new PublisherSecret(tokens[delivery.destination_id]),
        targetRef: delivery.target_ref,
        idempotencyKey: delivery.idempotency_key,
      });
      outcome = published;
      // D3: channel-level failures go to the database, which may auto-disable the channel; best effort, never blocks the finish.
      const failure = binding ? classifyChannelFailure(published) : null;
      if (binding && (failure === "E1" || failure === "E2" || failure === "E3")) {
        await client.rpc("report_channel_failure", {
          p_workspace_id: config.workspaceId, p_channel_id: binding.channelId, p_class: failure, p_code: published.ok ? "" : published.code,
        }).then(() => undefined, () => undefined);
      }
    }
    const completion = await client.rpc("finish_social_delivery", {
      p_workspace_id: config.workspaceId,
      p_id: delivery.id,
      p_external_id: outcome.ok ? outcome.externalId : null,
      p_error_code: outcome.ok ? null : outcome.code,
    });
    if (completion.error || !completion.data) throw new Error("sports_news_finish_failed");
    return stale ? "stale" : outcome.ok;
  }));

  const delivered = results.filter((result) => result.status === "fulfilled" && result.value === true).length;
  const staleSkipped = results.filter((result) => result.status === "fulfilled" && result.value === "stale").length;
  return { claimed: data.length, delivered, staleSkipped, deliveryFailures: results.length - delivered - staleSkipped };
}

/**
 * Resolves the destination tokens and the delivery route for this worker. Legacy route: env tokens + the configured Telegram destination
 * (unchanged). Dynamic route: ONLY the selected channel's decrypted credential for its destination; the legacy Telegram destination and
 * the review-bot token are NOT used (no fallback). Throws on any problem (fail closed).
 */
export async function resolveDeliveryTokens(client: Client, config: Config, notices: ReturnType<typeof readReviewNoticeConfig>) {
  const route = await resolveDeliveryRoute(client, config);
  const tokens = { ...config.tokens };
  if (route.mode === "dynamic") {
    if (config.telegramDestinationId) delete tokens[config.telegramDestinationId];
    tokens[route.binding.destinationId] = route.token;
    for (const f of route.fanout) tokens[f.binding.destinationId] = f.token;
    return { tokens, route };
  }
  if (config.telegramDestinationId && !tokens[config.telegramDestinationId]) {
    const { data, error } = await client.from("publishing_destinations").select("id")
      .eq("workspace_id", config.workspaceId).eq("id", config.telegramDestinationId)
      .eq("kind", "telegram").eq("status", "active").maybeSingle();
    if (error || !data || !notices) throw new Error("sports_news_telegram_destination_unavailable");
    tokens[data.id] = notices.botToken;
  }
  return { tokens, route };
}

export async function resolveTokens(client: Client, config: Config, notices: ReturnType<typeof readReviewNoticeConfig>) {
  return (await resolveDeliveryTokens(client, config, notices)).tokens;
}

export { telegramTargetId };

/** Multi-channel P3c: the auto targets with an open window this run. Sequential reads, bounded by the fan-out cap (design §3.5). */
export async function openAutoWindows<T extends { destinationId: string }>(client: Client, scope: { workspaceId: string; projectId: string }, targets: T[]) {
  const open: (T & { window: NonNullable<Awaited<ReturnType<typeof getTemporaryAutoWindow>>> })[] = [];
  for (const target of targets) {
    const window = await getTemporaryAutoWindow(client, { ...scope, destinationId: target.destinationId });
    if (window) open.push({ ...target, window });
  }
  return open;
}

export type { ResolvedRoute };

/**
 * Delivery-only run: sends already-approved deliveries (exact approved version,
 * claimed atomically by claim_social_deliveries with FOR UPDATE SKIP LOCKED, so
 * concurrent runs never claim the same row). It never reads RSS, never calls the
 * LLM, never drafts, and never creates or approves anything. While a temporary
 * auto-publish window owns the Telegram destination that destination is left to
 * it, exactly as in the full run. Bounded by DELIVERY_MAX_ROUNDS and a time budget.
 */
/**
 * FN10: best-effort retention of the Auto Post operation history (hidden rows older than 30 days). Runs on every
 * scheduler tick BEFORE the Off check, so cleanup is independent of the Auto Post mode. Scoped to the worker's
 * workspace/project by the database; touches no publishing/delivery data; no external or AI calls. Never fails a run.
 */
export async function purgeAutomationHistory(client: Awaited<ReturnType<typeof connectWorker>>, config: Config) {
  try {
    await client.rpc("purge_sports_automation_history", { p_workspace_id: config.workspaceId, p_project_id: config.projectId });
  } catch {
    // retention is housekeeping only
  }
}

export async function runSportsDelivery(
  config: Config, now: () => number = Date.now, timeBudgetMs: number = DELIVERY_TIME_BUDGET_MS, observe = true,
) {
  const notices = readReviewNoticeConfig();
  const client = await connectWorker(config);
  await purgeAutomationHistory(client, config);
  // FN08: Off stops delivery before any claim or external call.
  if (await readAutomationMode(client, config.workspaceId, config.projectId) === "off") {
    return { rounds: 0, claimed: 0, delivered: 0, deliveryFailures: 0, staleSkipped: 0, truncated: false, autoPublishActive: false, mode: "off" as const, skipped: "automation_off" as const };
  }
  // FN12: a delivery-only run is recorded only when it is the whole run (not when a scan tick delegates to it).
  const obs = observe ? await createRunObserver(client, config, "delivery_only") : noopObserver;
  const total = { rounds: 0, claimed: 0, delivered: 0, deliveryFailures: 0, staleSkipped: 0, truncated: false };
  let autoActive = false;
  try {
    await obs.stage("deliver");
    const { tokens, route } = await resolveDeliveryTokens(client, config, notices);
    // Multi-channel P3c: destinations with an open auto window are left to the auto path, as in the full run.
    const autoWindows = await openAutoWindows(client, config, autoTargets(route, tokens, config.telegramDestinationId));
    autoActive = autoWindows.length > 0;
    const approvedTokens = { ...tokens };
    for (const target of autoWindows) delete approvedTokens[target.destinationId];

    const started = now();
    for (;;) {
      if (total.rounds >= DELIVERY_MAX_ROUNDS || now() - started >= timeBudgetMs) {
        total.truncated = true;
        break;
      }
      const round = await sendApproved(client, config, approvedTokens, routeBindings(route));
      total.rounds += 1;
      total.claimed += round.claimed;
      total.delivered += round.delivered;
      total.deliveryFailures += round.deliveryFailures;
      total.staleSkipped += round.staleSkipped;
      if (round.claimed < DELIVERY_CLAIM_BATCH) break;
    }
  } catch (error) {
    await obs.finish("failed", "delivery_error", { claimed: total.claimed, delivered: total.delivered, deliveryFailures: total.deliveryFailures, staleSkipped: total.staleSkipped });
    throw error;
  }
  await obs.finish(total.deliveryFailures > 0 || total.truncated ? "partial" : "completed", total.truncated ? "time_budget" : undefined,
    { claimed: total.claimed, delivered: total.delivered, deliveryFailures: total.deliveryFailures, staleSkipped: total.staleSkipped });
  return { ...total, autoPublishActive: autoActive, mode: "on" as const, skipped: null };
}

export async function connectWorker(config: Config) {
  const env = getSupabaseEnv();
  const client = createClient<Database>(env.url, env.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: {
      headers: { [AGENT_ACTOR_HEADER]: "agent" },
      fetch: (input, init) => fetch(input, { ...init, signal: AbortSignal.timeout(10_000) }),
    },
  });
  const { error } = await client.auth.signInWithPassword({ email: config.email, password: config.password });
  if (error) throw new Error("sports_news_worker_auth_failed");

  return client;
}
