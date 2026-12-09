import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), loadOverview: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/w/workspace-1" }));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/app/w/_lib/overview", () => ({ loadOverview: mocks.loadOverview }));

import { summarizeSources } from "@/lib/sports-news/rss-sources";
import { sportsFeeds } from "@/lib/sports-news/sources";
import Overview from "./[workspaceId]/page";

const base = { fn12Configured: true, collectedToday: 5, pending: 2, news: [], modeRow: { mode: "semi", lastScanAt: "2026-12-01T08:00:00Z", intervalHours: 2, dailyQuota: 20, postsPerScan: 2 }, monitor: null, analytics: null, events: [], sources: null as unknown };

async function render(data: unknown) {
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Tin" } });
  mocks.loadOverview.mockResolvedValue(data);
  return renderToStaticMarkup(await Overview({ params: Promise.resolve({ workspaceId: "workspace-1" }) } as never));
}

describe("Operations Overview", () => {
  it("renders the four KPIs and never turns unknown into 0", async () => {
    const html = await render(base);
    for (const id of ["kpi-collected", "kpi-pending", "kpi-published", "kpi-failed"]) expect(html).toContain(`data-testid="${id}"`);
    expect(html).toMatch(/data-testid="kpi-published" data-known="no"/);
    expect(html).toMatch(/data-testid="kpi-failed" data-known="no"/);
    expect(html).toMatch(/data-testid="kpi-collected" data-known="yes"/);
    expect(html).toContain("Chưa có dữ liệu");
    expect(html).not.toContain("38");
  });
  it("shows a real zero as 0 and links pending approvals", async () => {
    const html = await render({ ...base, collectedToday: 0, pending: 3 });
    expect(html).toMatch(/data-testid="kpi-collected" data-known="yes"[\s\S]*?cp-kpi-value">0</);
    expect(html).toContain('href="/w/workspace-1/approvals"');
  });
  it("handles an unconfigured Auto Post and does not offer mode toggles", async () => {
    const html = await render({ ...base, fn12Configured: false, modeRow: null });
    expect(html).toContain("chưa được cấu hình");
    expect(html).not.toContain('name="mode"');
    expect(html).not.toContain("<form");
  });
  it("shows an error state when monitor reads fail and an empty state without data", async () => {
    expect(await render(base)).toContain("Không đọc được dữ liệu giám sát");
    const html = await render({ ...base, news: null });
    expect(html).toContain("Không đọc được danh sách tin");
  });
  it("lists recent news from real rows", async () => {
    const html = await render({ ...base, news: [{ source_url: "https://a.vn/x", title: "Tin thật", created_at: "2026-12-01T01:00:00Z", score: 8, has_image: false, assessment: null, post_id: null }] });
    expect(html).toContain("Tin thật");
  });

  // --- CP01-R1 ---
  const run = (over: Record<string, unknown> = {}) => ({ id: "r1", kind: "scan", configured_mode: "auto", scan_seq: 1, is_retry: false, stage: "collect", started_at: "2026-12-01T09:50:00Z", heartbeat_at: "2026-12-01T09:59:00Z", finished_at: null, outcome: null, reason: null, counters: {}, feeds: [], events: [], ...over });
  const monitorWith = (runs: unknown[]) => ({ server_now: "2026-12-01T10:00:00Z", confirmed_today: 0, attempts_today: 0, scan_status: null, scan_retries: null, runs });
  const autoRow = { mode: "auto", lastScanAt: null, intervalHours: 2, dailyQuota: 20, postsPerScan: 2 };

  it("QC01: unknown mode is explicit and never shown as Off", async () => {
    const html = await render({ ...base, modeRow: null });
    expect(html).toMatch(/data-testid="overview-monitor" data-status="mode-unknown" data-polling="yes"/);
    expect(html).toContain("Chưa xác định chế độ");
    expect(html).toContain("Không xác định được chế độ tự động");
    expect(html).not.toContain("Đã tắt");
    expect(html).not.toMatch(/Chế độ<\/dt><dd>Off/);
    expect(html).toMatch(/Chế độ<\/dt><dd>Không xác định/);
  });
  it("QC01: confirmed Off is distinct, does not poll and is not an error", async () => {
    const html = await render({ ...base, modeRow: { ...autoRow, mode: "off" }, monitor: monitorWith([]), analytics: null });
    expect(html).toMatch(/data-status="off" data-polling="no"/);
    expect(html).toContain("Đã tắt");
    expect(html).not.toContain("Chưa xác định chế độ");
    expect(html).toContain("không tự làm mới");
  });
  it("QC01: a failed monitor read is an error, not healthy/idle; missing runs and stale heartbeats are labelled", async () => {
    expect(await render({ ...base, modeRow: autoRow, monitor: null })).toMatch(/data-status="error"/);
    expect(await render({ ...base, modeRow: autoRow, monitor: monitorWith([]) })).toMatch(/data-status="no-data"/);
    const stale = await render({ ...base, modeRow: autoRow, monitor: monitorWith([run({ heartbeat_at: "2026-12-01T09:00:00Z" })]) });
    expect(stale).toMatch(/data-status="stale"/);
    expect(stale).toContain("Mất heartbeat");
    expect(await render({ ...base, modeRow: autoRow, monitor: monitorWith([run()]) })).toMatch(/data-status="running"/);
  });
  it("QC01: FN12 not configured is its own state and shows no operational RSS count", async () => {
    const html = await render({ ...base, fn12Configured: false, modeRow: null });
    expect(html).toMatch(/data-status="unconfigured" data-polling="no"/);
    expect(html).not.toMatch(/\d+ nguồn/);
    expect(html).toMatch(/Nguồn RSS<\/dt><dd>Chưa cấu hình/);
  });
  it("QC03: RSS catalog size is shown only when the FN12 target is verified, labelled as the static worker catalog", async () => {
    const html = await render({ ...base, modeRow: autoRow, monitor: monitorWith([]), sources: summarizeSources({ kind: "legacy" }) });
    expect(html).toContain(`Nguồn RSS</dt><dd><a href="/w/workspace-1/news?tab=sources">${sportsFeeds.length} bật / ${sportsFeeds.length} cấu hình (tối đa 20/lượt)</a>`);
    const unknown = await render({ ...base, modeRow: autoRow, monitor: monitorWith([]), sources: summarizeSources({ kind: "failed" }) });
    expect(unknown).toContain("Chưa đọc được cấu hình");
    expect(unknown).not.toMatch(/\d+ bật \//);
    expect(html).toContain("Chưa có lượt quét ghi nhận");
    const scanned = await render({ ...base, modeRow: autoRow, monitor: monitorWith([run({ finished_at: "2026-12-01T09:55:00Z", stage: "done", outcome: "completed", feeds: [{ feed_index: 0, state: "ok", duration_ms: 10, accepted_count: 2, feed_key: null, failure_code: null }, { feed_index: 1, state: "failed", duration_ms: 10, accepted_count: null, feed_key: null, failure_code: "timeout" }] })]) });
    expect(scanned).toContain("1/2 nguồn");
  });
  it("QC04: a feed with null accepted_count is not shown as 0", async () => {
    const html = await render({ ...base, modeRow: autoRow, monitor: monitorWith([run({ finished_at: "2026-12-01T09:55:00Z", stage: "done", outcome: "completed", feeds: [{ feed_index: 0, state: "ok", duration_ms: 10, accepted_count: null, feed_key: null, failure_code: null }] })]) });
    expect(html).toContain("chưa ghi nhận số bài");
    expect(html).not.toContain("0 bài hợp lệ");
  });
  it("QC04: KPI cards label Auto-only deliveries, the window and the unit", async () => {
    const html = await render({ ...base, modeRow: autoRow, monitor: monitorWith([]), analytics: { server_now: "2026-12-01T10:00:00Z", time_zone: "Asia/Dubai", telemetry_since: null, days: [{ day: "2026-12-01", confirmed: 1, attempts: 1, failed: 0, uncertain: 0, sending: 0, scans: 0, scans_finished: 0, outcomes: {}, coverage: "none", counters: {} }], scans: [] } });
    for (const caption of ["Tin RSS hôm nay", "Đang chờ duyệt", "Auto Post · Hôm nay"]) expect(html).toContain(caption);
    expect(html).toContain("không gồm Semi"); // metric definition stays in the accessible detail
    const visible = html.replace(/<span class="sr-only">.*?<\/span>/g, "").replace(/ title="[^"]*"/g, "");
    expect(visible).not.toMatch(/stories|posts|deliveries/i);
    expect(visible).not.toContain("Chưa có dữ liệu ·");
    expect(visible).not.toContain("Dubai");
    expect(html).not.toContain("giờ Dubai");
  });
  it("CP01 hotfix: unknown KPI shows a dash and a short visible 'Chưa có dữ liệu', never 0", async () => {
    const html = await render({ ...base, modeRow: autoRow, monitor: null, analytics: null });
    expect(html).toContain('data-testid="kpi-published" data-known="no"');
    expect(html).toContain('<span class="cp-kpi-unknown">Chưa có dữ liệu</span>');
    expect(html).toContain("Auto Post · Hôm nay");
  });
  it("QC02: the action panel never says 'nothing to do' when a source is unknown", async () => {
    const unknown = await render({ ...base, pending: null, modeRow: autoRow, monitor: monitorWith([]), analytics: null });
    expect(unknown).toContain('data-testid="actions-partial"');
    expect(unknown).not.toContain('data-testid="actions-clear"');
    const partial = await render({ ...base, pending: 4, modeRow: autoRow, monitor: monitorWith([]), analytics: null });
    expect(partial).toContain('href="/w/workspace-1/approvals"');
    expect(partial).toContain("Dữ liệu chưa đầy đủ");
    const clearDay = { day: "2026-12-01", confirmed: 0, attempts: 0, failed: 0, uncertain: 0, sending: 0, scans: 0, scans_finished: 0, outcomes: {}, coverage: "none", counters: {} };
    const clear = await render({ ...base, pending: 0, modeRow: autoRow, monitor: monitorWith([]), analytics: { server_now: "2026-12-01T10:00:00Z", time_zone: "Asia/Dubai", telemetry_since: null, days: [clearDay], scans: [] } });
    expect(clear).toContain('data-testid="actions-clear"');
    expect(clear).not.toContain('data-testid="actions-partial"');
  });

  it("#107: single ModuleHeader H1 Tổng quan; CP02.2 hero kept as non-H1 body; no eyebrow, no repeated Dubai labels", async () => {
    const html = await render(base);
    expect(html.match(/<h1/g)).toHaveLength(1);
    expect(html).toContain('<h1 class="module-title" data-testid="overview-title">Tổng quan</h1>');
    expect(html).toContain('<p class="cp-hero-tagline">Your content. <span>Your control.</span></p>');
    expect(html).not.toContain("football-page-header");
    expect(html).not.toContain("football-eyebrow");
    expect(html).not.toContain("Tổng quan vận hành");
    expect(html).not.toContain("Dubai");
  });
  it("CP01 hotfix: news and mode events share one newest-first timeline, DD/MM HH:mm Dubai, invalid last", async () => {
    const html = await render({ ...base,
      news: [{ source_url: "https://a/1", title: "Tin cũ", created_at: "2026-12-01T01:00:00Z" }, { source_url: "https://a/2", title: "Tin hỏng", created_at: "not-a-date" }],
      events: [{ from_mode: "off", to_mode: "auto", created_at: "2026-12-01T03:30:00Z" }] });
    const order = ["Chế độ OFF → AUTO", "Tin cũ", "Tin hỏng"].map((t) => html.indexOf(t));
    expect(order.every((i) => i >= 0)).toBe(true);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
    expect(html).toContain("01/12 07:30");
    expect(html).toContain("01/12 05:00");
    expect(html).toContain("Không rõ thời gian");
  });
  it("CP01 hotfix: empty and unreadable timeline states stay distinct", async () => {
    expect(await render(base)).toContain("Chưa có hoạt động nào");
    expect(await render({ ...base, news: null, events: null })).toContain("Không đọc được hoạt động gần đây");
    expect(await render({ ...base, news: null, events: [{ from_mode: "off", to_mode: "semi", created_at: "2026-12-01T03:30:00Z" }] })).toContain("Không đọc được danh sách tin");
  });
});
