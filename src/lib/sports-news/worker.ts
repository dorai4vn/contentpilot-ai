import "server-only";

import { createHash } from "node:crypto";

import type { Json } from "@/types/database";
import { AutomationOffError, assertAutomationNotOff, readAutomationMode } from "./automation-mode";
import { DELIVERY_TIME_BUDGET_MS, connectWorker, purgeAutomationHistory, resolveDeliveryTokens, openAutoWindows, runSportsDelivery, sendApproved, telegramTargetId, type Config } from "./delivery-worker";
import { autoTargets, routeBindings } from "./route-resolution";
import { sendTemporarySportsPost } from "./auto-delivery";
import { AUTO_PUBLISH_MAX_PER_RUN } from "./temporary-auto-publish";
import { assessSportsNews, writeSportsDraft } from "./editor";
import { loadEventHistory } from "./event-history";
import { buildEventIdentity, buildEventPayload, classifyEvent, manualReviewReason, type EventDecision, type EventIdentity, type KnownEvent, type ManualReviewReason } from "./event-identity";
import { collectSportsNews } from "./feeds";
import { createRunObserver, noopObserver, type RunObserver } from "./run-monitor";
import { classifyFootballRelevance } from "./football-relevance";
import { sportsFeeds } from "./sources";
import { classifySourceRead } from "./rss-sources";
import { dubaiDate, publishedToday } from "./publication-day";
import { IMAGE_POLICY_VERSION, imageSkipReason } from "./image-policy";
import { createImageBudget } from "./image-budget";
import { customSourceImageHosts, type ImageQcOutcome } from "./image-acquisition";
import { findSourceSportsPhoto } from "./source-photo";
import { readReviewNoticeConfig, sendReviewNotices } from "./review-notices";
import { inspectTelegramSetup } from "./telegram-setup";
import { footballPriority, scoreSportsNews, selectSportsNews, SPORTS_NEWS_DRAFT_CALL_BUDGET, SPORTS_NEWS_OUTPUT_PER_SCAN, SPORTS_SCORING_RUBRIC } from "./scoring";

export {
  DELIVERY_CLAIM_BATCH, DELIVERY_MAX_ROUNDS, DELIVERY_TIME_BUDGET_MS, DISPATCH_TIME_BUDGET_MS,
  readSportsNewsConfig, runSportsDelivery,
} from "./delivery-worker";

function headlineKey(title: string): string {
  const normalized = title.toLocaleLowerCase("vi").normalize("NFC").replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  return createHash("sha256").update(normalized).digest("hex");
}

export async function checkSportsNewsSetup(config: Config, channelUsername?: string) {
  const client = await connectWorker(config);
  const notices = readReviewNoticeConfig();
  const { data, error } = await client.from("content_projects").select("id")
    .eq("workspace_id", config.workspaceId).eq("id", config.projectId).is("archived_at", null).maybeSingle();
  if (error || !data) throw new Error("sports_news_project_unavailable");
  return {
    workerReady: true,
    telegram: notices ? await inspectTelegramSetup(notices.botToken, notices.chatId, channelUsername) : null,
  };
}

type RunHolder = { obs: RunObserver };
type ScanReport = {
  mode: string; skipped: string | null; scanFailed?: boolean; itemFailures: number; autoPublishFailures: number;
  deliveryFailures: number; feedsUnavailable: string[];
};

/** FN12: maps the real report of an execution to a terminal outcome. Observability only; never changes the report. */
function outcomeOf(report: ScanReport): { outcome: "completed" | "partial" | "failed" | "stopped"; reason?: string } {
  if (report.mode === "stopped") return { outcome: "stopped", reason: "automation_off" };
  if (report.scanFailed) return { outcome: "failed", reason: "all_feeds_unavailable" };
  if (report.itemFailures > 0 || report.autoPublishFailures > 0 || report.deliveryFailures > 0 || report.feedsUnavailable.length > 0) {
    return { outcome: "partial", reason: report.feedsUnavailable.length > 0 && report.itemFailures === 0 ? "feeds_unavailable" : "item_failures" };
  }
  return { outcome: "completed" };
}

export async function runSportsNews(config: Config, testDate?: string) {
  const holder: RunHolder = { obs: noopObserver };
  let report: Awaited<ReturnType<typeof executeSportsNews>>;
  try {
    report = await executeSportsNews(config, testDate, holder);
  } catch (error) {
    await holder.obs.finish("failed", "worker_error");
    throw error;
  }
  const { outcome, reason } = outcomeOf(report as ScanReport);
  await holder.obs.finish(outcome, reason);
  return report;
}

async function executeSportsNews(config: Config, testDate: string | undefined, holder: RunHolder) {
  const notices = readReviewNoticeConfig();
  const client = await connectWorker(config);
  await purgeAutomationHistory(client, config);
  // FN08: Off stops RSS, AI, image processing, review notices and delivery before any external call.
  if (await readAutomationMode(client, config.workspaceId, config.projectId) === "off") {
    return { mode: "off" as const, skipped: "automation_off" as const, claimed: 0, delivered: 0, deliveryFailures: 0, staleSkipped: 0, autoPublishActive: false, autoPublishUntil: null, autoPublished: 0, autoPublishFailures: 0, semanticDuplicates: 0, followUps: 0, eventEvidenceFailures: 0, feedsUnavailable: [] as string[], assessed: 0, drafted: 0, itemFailures: 0 };
  }
  // FN09 scan gate (DB-side, row-locked): a tick before the configured interval, a concurrent tick or an
  // unconfigured project does no RSS/AI/image work. Approved deliveries still flow via the delivery-only run.
  // Manual test runs (testDate) never touch the cadence.
  let postsPerScan = SPORTS_NEWS_OUTPUT_PER_SCAN;
  if (!testDate) {
    const gate = await client.rpc("begin_sports_scan", { p_workspace_id: config.workspaceId, p_project_id: config.projectId });
    if (gate.error || !gate.data?.[0]) throw new Error("sports_news_scan_gate_failed");
    // FN12: a due gate is an actual scan; a not-due tick that only delivers approved items is recorded as such.
    holder.obs = await createRunObserver(client, config, gate.data[0].due ? "scan" : "tick_delivery", gate.data[0].is_retry);
    if (!gate.data[0].due) {
      await holder.obs.stage("deliver");
      const deliveryOnly = await runSportsDelivery(config, Date.now, DELIVERY_TIME_BUDGET_MS, false);
      await holder.obs.counters({ claimed: deliveryOnly.claimed, delivered: deliveryOnly.delivered, deliveryFailures: deliveryOnly.deliveryFailures, staleSkipped: deliveryOnly.staleSkipped });
      return { autoPublishUntil: null, autoPublished: 0, autoPublishFailures: 0, semanticDuplicates: 0, followUps: 0, eventEvidenceFailures: 0, feedsUnavailable: [] as string[], assessed: 0, drafted: 0, itemFailures: 0, ...deliveryOnly, mode: deliveryOnly.mode, skipped: "scan_not_due" as const };
    }
    postsPerScan = gate.data[0].posts_per_scan;
  }
  const scoringResult = await client.from("sports_news_scoring_configs")
    .select("version,threshold,reach_weight,importance_weight,freshness_weight,engagement_weight,fallback_mode")
    .eq("workspace_id", config.workspaceId).eq("project_id", config.projectId).maybeSingle();
  if (scoringResult.error) throw new Error("sports_news_scoring_config_failed");
  const scoring = scoringResult.data;
  const threshold = scoring?.threshold ?? config.threshold;
  const weights = scoring ? {
    reach: scoring.reach_weight / 100,
    eventImportance: scoring.importance_weight / 100,
    freshness: scoring.freshness_weight / 100,
    engagement: scoring.engagement_weight / 100,
  } : SPORTS_SCORING_RUBRIC.weights;
  const { tokens, route } = await resolveDeliveryTokens(client, config, notices);
  const destinations = testDate
    ? Object.keys(tokens).filter((id) => id === telegramTargetId(route, config.telegramDestinationId))
    : Object.keys(tokens);
  if (testDate && destinations.length !== 1) throw new Error("sports_news_test_destination_required");
  // Multi-channel P3c: every destination (primary + fan-out) with an open auto window is owned by the auto path this run.
  const autoWindows = testDate ? [] : await openAutoWindows(client, config, autoTargets(route, tokens, config.telegramDestinationId));
  const approvedTokens = { ...tokens };
  for (const target of autoWindows) delete approvedTokens[target.destinationId];
  const obs = holder.obs;
  await obs.stage("deliver");
  const delivery = await sendApproved(client, config, testDate ? {} : approvedTokens, routeBindings(route));
  await obs.counters({ claimed: delivery.claimed, delivered: delivery.delivered, deliveryFailures: delivery.deliveryFailures, staleSkipped: delivery.staleSkipped });
  const alert = () => sendReviewNotices(client, config.workspaceId, config.projectId, notices);
  const now = Date.now();
  // FN09 scan outcome: a collection that throws or finds EVERY feed unavailable is a transient failure (the DB gate then
  // allows a bounded retry on a later scheduler tick); a successful scan with no matching articles is not a failure.
  // The outcome is recorded before any AI/delivery work, so a retry can never repeat AI calls or deliveries.
  const reportScan = async (ok: boolean) => { if (!testDate) await client.rpc("finish_sports_scan", { p_workspace_id: config.workspaceId, p_project_id: config.projectId, p_ok: ok }); };
  let feed: Awaited<ReturnType<typeof collectSportsNews>>;
  // CP02.1: the sources of THIS scan are read now (no redeploy). Fail closed: only an explicitly missing RPC (migration not
  // applied) means "built-in catalogue"; any other read problem aborts this scan as a retryable failure, so a built-in that
  // the owner disabled is never scanned on a transient error. Manual test runs always use the built-in catalogue.
  let scanSources = [...sportsFeeds];
  if (!testDate) {
    const listed = await Promise.resolve(client.rpc("list_sports_rss_sources", { p_workspace_id: config.workspaceId, p_project_id: config.projectId }))
      .catch(() => null);
    const read = classifySourceRead(listed);
    if (read.kind === "failed") {
      await obs.event("collect", "sources_read_failed").catch(() => undefined);
      await reportScan(false).catch(() => undefined);
      throw new Error("sports_sources_unavailable");
    }
    if (read.kind === "legacy") await obs.event("collect", "sources_legacy_schema").catch(() => undefined);
    else scanSources = read.sources;
  }
  const sourceImageHosts = customSourceImageHosts(scanSources);
  await obs.stage("collect", { feedsTotal: scanSources.length });
  try { feed = await collectSportsNews(now, (progress) => obs.feed(progress), scanSources); } catch (error) { await reportScan(false).catch(() => undefined); throw error; }
  const { unavailableSources } = feed;
  const scanFailed = scanSources.length > 0 && unavailableSources.length >= scanSources.length;
  await reportScan(!scanFailed);
  await obs.flush();
  await obs.counters({ feedsOk: scanSources.length - unavailableSources.length, feedsFailed: unavailableSources.length, collected: feed.articles.length });
  if (scanFailed) await obs.event("collect", "all_feeds_unavailable", { feedsFailed: unavailableSources.length });
  const articles = feed.articles.filter((item) => testDate
    ? item.publishedAt <= now && dubaiDate(item.publishedAt) === testDate
    : publishedToday(item.publishedAt, now));
  const report = { mode: "on" as "on" | "stopped", skipped: null as "automation_off" | null, ...delivery, autoPublishActive: autoWindows.length > 0, autoPublishUntil: autoWindows[0]?.window.ends_at ?? null, persistentAuto: autoWindows[0]?.window.persistent ?? false, autoPublished: 0, autoPublishFailures: 0, semanticDuplicates: 0, followUps: 0, eventEvidenceFailures: 0, feedsUnavailable: unavailableSources, scanFailed, assessed: 0, drafted: 0, itemFailures: 0 };
  await obs.stage("filter", { today: articles.length });
  if (!articles.length) { await obs.event("filter", "no_articles_today"); return { ...report, ...await alert() }; }

  const seen = await client
    .from("sports_news_items")
    .select("source_url, headline_key, event_identity, post_id, assessment, created_at")
    .eq("workspace_id", config.workspaceId)
    .eq("project_id", config.projectId)
    .gte("created_at", new Date(now - 2 * 24 * 60 * 60 * 1000).toISOString())
    .order("created_at", { ascending: false })
    .limit(800);
  if (seen.error) throw new Error("sports_news_history_failed");
  const urls = new Set(seen.data.map((item) => item.source_url));
  const headlines = new Set(seen.data.map((item) => item.headline_key));
  // Only events that became an actual, non-archived, non-rejected post may suppress a later report.
  // Low-score, failed, unselected or merely discovered items never do.
  const history = await loadEventHistory(client, config.workspaceId, seen.data);
  const knownEvents: KnownEvent[] = history.blocking;
  const skippedEvents: { url: string; key: string; identity: EventIdentity; verdict: EventDecision }[] = [];
  // FN11-D5c: non-football stories never reach the paid scoring/caption path.
  const prioritized = articles.filter((item) => classifyFootballRelevance({ title: item.title, summary: item.summary, categories: item.categories ?? null }).football).map((item) => ({ item, priority: footballPriority(item.title, [item.summary, item.categories].filter(Boolean).join(" ")) }))
    .sort((a, b) => a.priority - b.priority || b.item.publishedAt - a.item.publishedAt);
  const candidates: { item: (typeof articles)[number]; key: string; priority: number; identity: EventIdentity; verdict: EventDecision; reconsidered: boolean }[] = [];
  for (const { item, priority } of prioritized) {
    const key = headlineKey(item.title);
    if (urls.has(item.url) || headlines.has(key)) continue;
    // Semantic check (FN05): same real-world event as an already accepted post is skipped with evidence;
    // a meaningful follow-up (result after preview, firmer status, changed score) continues as a linked
    // candidate. Candidates of this run never block each other here: that is decided after scoring.
    const identity = buildEventIdentity(item);
    const verdict = classifyEvent(identity, knownEvents);
    if (verdict.decision === "duplicate") {
      if (skippedEvents.length < 30) skippedEvents.push({ url: item.url, key, identity, verdict });
      report.semanticDuplicates += 1;
      continue;
    }
    if (verdict.decision === "follow_up") report.followUps += 1;
    urls.add(item.url);
    headlines.add(key);
    // A post of this event that was archived/rejected without ever being sent no longer blocks, but a report
    // of the same event is then reconsidered by a human only (never through the auto-publish window).
    const reconsidered = identity.subjectKind !== "unresolved" && classifyEvent(identity, history.reconsidered).decision !== "new";
    candidates.push({ item, key, priority, identity, verdict, reconsidered });
    if (candidates.length === (testDate ? 16 : 20)) break;
  }

  await obs.counters({ football: prioritized.length, candidates: candidates.length, semanticDuplicates: report.semanticDuplicates, followUps: report.followUps });
  if (!candidates.length) await obs.event("filter", "no_new_candidates");
  // Safe checkpoint: nothing has been sent to the AI yet. A late Off switch ends the run without any AI call.
  try { await assertAutomationNotOff(client, config.workspaceId, config.projectId); } catch (error) {
    if (error instanceof AutomationOffError) { await obs.event("filter", "stopped_automation_off"); return { ...report, mode: "stopped" as const, skipped: "automation_off" as const }; }
    throw error;
  }
  await obs.stage("assess");
  const assessments = await Promise.allSettled(candidates.map(async ({ item, key, priority, identity, verdict, reconsidered }) => {
    const assessment = await assessSportsNews(item);
    return { item, key, priority, identity, verdict, reconsidered, assessment, ...scoreSportsNews(assessment, item.publishedAt, now, weights) };
  }));
  const assessed = assessments.flatMap((result) => result.status === "fulfilled" ? [result.value] : []);
  report.assessed = assessed.length;
  report.itemFailures = assessments.length - assessed.length;
  // Same-run duplicates: the highest-scoring report of an event leads; weaker rewrites of it never take a slot
  // and can never suppress a stronger one (ranking happens AFTER scoring). A weaker report is only an alternate:
  // it is persisted as a skip only once its event really became a post, so a failed or unselected lead never
  // costs the event its alternates (they stay eligible for the bounded same-run fallback and for the next run).
  type Scored = (typeof assessed)[number];
  const accepted: KnownEvent[] = [];
  const leads: Scored[] = [];
  const alternates = new Map<string, Scored[]>();
  for (const entry of [...assessed].sort((a, b) => b.score - a.score || a.priority - b.priority)) {
    const verdict = classifyEvent(entry.identity, accepted);
    if (verdict.decision === "duplicate") {
      const lead = leads.find((candidate) => candidate.item.url === verdict.matched.sourceUrl);
      if (lead) {
        alternates.set(lead.key, [...(alternates.get(lead.key) ?? []), { ...entry, verdict: { ...verdict, reasons: [{ code: "same_run_weaker_report" }, ...verdict.reasons] } }]);
        continue;
      }
    }
    // A same-run follow-up (e.g. the result scored below its preview) is linked to the lead it extends.
    if (verdict.decision === "follow_up") entry.verdict = { ...verdict, reasons: [{ code: "same_run_follow_up" }, ...verdict.reasons] };
    accepted.push({ identity: entry.identity, sourceUrl: entry.item.url, title: entry.item.title, origin: "stored" });
    leads.push(entry);
  }
  const selection = selectSportsNews(leads, threshold, scoring?.fallback_mode ?? "highest", postsPerScan);
  const fallback = !testDate && selection.fallback;
  const selected = testDate ? (selection.fallback ? [] : selection.selected.slice(0, 1)) : selection.selected;
  const selectedKeys = new Set(selected.map((entry) => entry.key));
  await obs.counters({ assessed: assessed.length, itemFailures: report.itemFailures, selected: selected.length });
  if (fallback) await obs.event("assess", "fallback_selection", { selected: selected.length });
  if (!selected.length) await obs.event("assess", "nothing_selected");
  await obs.stage("draft");
  const imageOutcomes = { imagesAccepted: 0, imagesRejected: 0 };

  const evidence = await Promise.allSettled(skippedEvents.map(({ url, key, identity, verdict }) =>
    client.rpc("record_sports_news_event_duplicate", {
      p_workspace_id: config.workspaceId,
      p_project_id: config.projectId,
      p_source_url: url,
      p_headline_key: key,
      p_event: buildEventPayload(identity, verdict) as unknown as Json,
    })));
  // Evidence failures are reported, never swallowed.
  report.eventEvidenceFailures = evidence.filter((entry) => entry.status === "rejected" || entry.value.error).length;
  report.itemFailures += report.eventEvidenceFailures;

  type Saved = { id: string; title: string; body: string; publishedAt: number; manual: ManualReviewReason | null };
  // Existing AI budget: never more draft calls than one run could already make (SPORTS_NEWS_DRAFT_CALL_BUDGET), separate from the 3-post output cap.
  let draftCalls = 0;
  const reportOf = (entry: Scored) => manualReviewReason(entry.identity, entry.verdict, entry.reconsidered);
  const record = async (entry: Scored, materialize: boolean): Promise<Saved | null> => {
    const { item, key, priority, identity, verdict, assessment, score, reach, freshness } = entry;
    const decision = materialize ? (fallback ? "highest_below_threshold" : "threshold_met") : "below_threshold";
    let draft = null;
    if (materialize) {
      await assertAutomationNotOff(client, config.workspaceId, config.projectId);
      draftCalls += 1;
      draft = await writeSportsDraft(item);
      await assertAutomationNotOff(client, config.workspaceId, config.projectId);
    }
    const imageBudget = createImageBudget();
    const imageQc: ImageQcOutcome[] = [];
    const photo = draft ? await findSourceSportsPhoto(item, imageBudget, (outcome) => { if (imageQc.length < 10) imageQc.push(outcome); }, sourceImageHosts) : null;
    if (!testDate && !publishedToday(item.publishedAt)) return null;
    const manual = reportOf(entry);
    const result = await client.rpc("record_sports_news_event_assessment", {
      p_workspace_id: config.workspaceId,
      p_project_id: config.projectId,
      p_source_url: item.url,
      p_headline_key: key,
      p_score: score,
      p_title: draft?.title ?? null,
      p_body: draft?.body ?? null,
      p_image: photo?.image ?? null,
      p_reason: draft ? `${testDate ? "Đăng thử Telegram · " : ""}RSS · ${score}/10${fallback ? " · Cao nhất lượt quét, dưới ngưỡng" : ""} · ${assessment.reason}`.slice(0, 500) : null,
      p_assessment: {
        ...assessment, rubricVersion: SPORTS_SCORING_RUBRIC.version, reach, freshness, priority, decision,
        ...(testDate ? { testPublishUntil: new Date(now + 24 * 60 * 60 * 1000).toISOString() } : {}),
        threshold, scoringVersion: scoring?.version ?? 0, weights, components: {
          playerPopularity: assessment.playerPopularity, teamPopularity: assessment.teamPopularity,
          competitionPopularity: assessment.competitionPopularity, eventImportance: assessment.eventImportance,
          engagement: assessment.engagement,
          reach, freshness,
        },
        title: item.title, photo: photo?.metadata ?? null,
        // IPL: structured rejected-candidate outcomes (deterministic checks; original reason kept). No review state.
        imageQc: photo ? [] : imageQc.map((o) => ({ ...o, url: o.url.slice(0, 300) })), publishedAt: new Date(item.publishedAt).toISOString(),
      },
      p_destinations: destinations,
      p_event: buildEventPayload(identity, verdict, manual) as unknown as Json,
    });
    if (result.error) throw new Error("sports_news_record_failed");
    // IPL: only an accepted article image gets database evidence (hash recomputed by the database from the stored bytes;
    // exact-byte duplicates of another post in this workspace are refused there). A story without evidence is never
    // claimed, delivered or auto-published; it stays a draft in review. Each skip is logged with a DISTINCT reason.
    if (result.data && draft) {
      const postId = result.data;
      const skip = (reason: string) => client.rpc("record_sports_image_skip", {
        p_workspace_id: config.workspaceId, p_project_id: config.projectId, p_post_id: postId, p_post_version: 1,
        p_destination_id: null as unknown as string, p_stage: "record", p_reason: reason,
      }).then(() => undefined, () => undefined);
      if (!photo) {
        const reason = imageSkipReason(imageQc);
        console.warn("sports_news_image_skip", { reason, outcomes: imageQc.map((o) => o.reason) });
        imageOutcomes.imagesRejected += 1;
        await skip(reason);
      } else {
        const attested = await client.rpc("attest_sports_image", {
          p_workspace_id: config.workspaceId, p_post_id: postId, p_post_version: 1, p_policy_version: IMAGE_POLICY_VERSION,
          // Digest of the exact bytes just stored; the database recomputes and must match (hex bytea).
          p_expected_sha256: `\\x${photo.metadata.sha256}`,
        }).then((r) => r, () => ({ data: null, error: true }));
        // false => duplicate of another post's exact bytes (the database logs image_duplicate) or bytes mismatch.
        // FN12/IPL: an image counts as accepted only once the database attested its exact bytes (not on acquisition alone).
        if (attested.data === true) imageOutcomes.imagesAccepted += 1; else imageOutcomes.imagesRejected += 1;
        if (attested.data !== true) console.warn("sports_news_image_skip", { reason: attested.error ? "attest_failed" : "not_attested" });
      }
    }
    return result.data && draft
      ? { id: result.data, title: draft.title, body: draft.body, publishedAt: item.publishedAt, manual } : null;
  };

  // Settles one selected event: the lead first, then (only if the lead FAILED before a post existed) its
  // alternates in rank order, within the draft budget. A null result (stale or database-rejected duplicate) is a
  // legitimate outcome, not a failure, and never triggers a fallback.
  const settle = async (lead: Scored): Promise<{ saved: Saved | null; failed: boolean; used: Scored | null }> => {
    const queue = [lead, ...(alternates.get(lead.key) ?? []).filter((alt) => alt.score >= threshold || fallback)];
    let failed = false;
    for (const [index, entry] of queue.entries()) {
      if (index > 0 && draftCalls >= SPORTS_NEWS_DRAFT_CALL_BUDGET) break;
      try {
        return { saved: await record(entry, true), failed: false, used: entry };
      } catch (error) {
        if (error instanceof AutomationOffError) { report.mode = "stopped"; report.skipped = "automation_off"; break; }
        failed = true;
        report.itemFailures += 1;
      }
    }
    return { saved: null, failed, used: null };
  };
  const settled = await Promise.all(selected.map(settle));
  // Off arrived mid-run: stop at this checkpoint (no further AI, image, notice or delivery work).
  if (report.mode === "stopped") {
    await obs.event("draft", "stopped_automation_off");
    return { ...report, drafted: settled.filter((entry) => entry.saved).length };
  }
  const usedKeys = new Set(settled.flatMap((entry) => entry.used ? [entry.used.key] : []));
  const materializedLeads = new Set(selected.filter((_, index) => !settled[index].failed).map((entry) => entry.key));

  // Weaker reports are persisted as skips only for an event that really became a post (or already was one).
  const lateSkips: typeof skippedEvents = [];
  for (const lead of leads) {
    if (!materializedLeads.has(lead.key)) continue;
    for (const alt of alternates.get(lead.key) ?? []) {
      if (usedKeys.has(alt.key)) continue;
      report.semanticDuplicates += 1;
      if (lateSkips.length < 30) lateSkips.push({ url: alt.item.url, key: alt.key, identity: alt.identity, verdict: alt.verdict });
    }
  }
  const lateEvidence = await Promise.allSettled(lateSkips.map(({ url, key, identity, verdict }) =>
    client.rpc("record_sports_news_event_duplicate", {
      p_workspace_id: config.workspaceId, p_project_id: config.projectId, p_source_url: url, p_headline_key: key,
      p_event: buildEventPayload(identity, verdict) as unknown as Json,
    })));
  const lateFailures = lateEvidence.filter((entry) => entry.status === "rejected" || entry.value.error).length;
  report.eventEvidenceFailures += lateFailures;
  report.itemFailures += lateFailures;

  // Low-score reports are recorded without a post (never blocking). A used fallback alternate is already recorded.
  const lows = assessed.filter((entry) => entry.score < threshold && !selectedKeys.has(entry.key) && !usedKeys.has(entry.key));
  const lowResults = await Promise.allSettled(lows.map((entry) => record(entry, false)));

  const drafts = settled.flatMap((entry) => entry.saved ? [entry.saved] : []);
  report.drafted = drafts.length;
  await obs.counters({ drafted: drafts.length, ...imageOutcomes, belowThreshold: lows.length, itemFailures: report.itemFailures, semanticDuplicates: report.semanticDuplicates });
  if (autoWindows.length) {
    await obs.stage("publish");
    // Only regular eligible drafts may be auto-published. Unresolved identities, follow-ups, uncertain facts and
    // reconsidered (previously archived/rejected) events are manual review only; the database enforces it too.
    // Persistent Auto (owner-approved FN08) also permits those; confirmed duplicates never become drafts.
    // FN12-D: each attempted draft ends in exactly one measured fate; a throw (fate unknown) is counted as errored.
    const fates = { autoDelivered: 0, autoDeliveryFailed: 0, autoImageRejected: 0, autoClaimDenied: 0, autoErrored: 0 };
    const fateKey = { delivered: "autoDelivered", delivery_failed: "autoDeliveryFailed", image_rejected: "autoImageRejected", claim_denied: "autoClaimDenied" } as const;
    const sent: PromiseSettledResult<boolean>[] = [];
    // One destination after another (in-flight sends stay bounded by the per-run draft limit); each (draft, destination) is its own lease.
    // Same time budget as approved dispatch: destinations not reached keep their pending requests for the next tick.
    const autoStarted = Date.now();
    for (const target of autoWindows) {
      if (Date.now() - autoStarted >= DELIVERY_TIME_BUDGET_MS) { await obs.event("publish", "auto_time_budget").catch(() => undefined); break; }
      const eligible = target.window.persistent ? drafts : drafts.filter((draft) => draft.manual === null);
      const dest = { workspaceId: config.workspaceId, projectId: config.projectId, destinationId: target.destinationId, kind: target.kind };
      sent.push(...await Promise.allSettled(eligible.slice(0, target.window.persistent ? postsPerScan : AUTO_PUBLISH_MAX_PER_RUN).map(async (draft) => {
        let fate: keyof typeof fates = "autoErrored";
        try {
          return await sendTemporarySportsPost(client, dest, target.token, draft, (outcome) => { fate = fateKey[outcome]; }, target.binding);
        } finally { fates[fate] += 1; }
      })));
    }
    report.autoPublished = sent.filter((item) => item.status === "fulfilled" && item.value).length;
    report.autoPublishFailures = sent.length - report.autoPublished;
    await obs.counters({ autoPublished: report.autoPublished, autoPublishFailures: report.autoPublishFailures, autoAttempted: sent.length, ...fates });
  }
  report.itemFailures += lowResults.filter((item) => item.status === "rejected").length;
  return { ...report, ...await alert() };
}
