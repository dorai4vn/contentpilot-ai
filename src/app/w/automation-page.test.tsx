import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), rpc: vi.fn(), from: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/sports-news/control-target", () => ({ resolveRoutedTarget: async () => ({
  workspaceId: "workspace-1", projectId: "project-1", destinationId: "destination-1", route: "legacy", channelId: null,
}) }));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ rpc: mocks.rpc, from: (table: string) => table === "social_channels" ? chain() : mocks.from(table) }) }));
vi.mock("@/app/w/[workspaceId]/automation/actions", () => ({
  setAutomationMode: vi.fn(), setDeliveryRoute: vi.fn(), emergencyStop: vi.fn(), saveScoring: vi.fn(), resetScoring: vi.fn(),
}));

import AutomationPage from "./[workspaceId]/automation/page";

function chain(): unknown { return new Proxy({}, { get: (_t, key) => key === "limit" ? async () => ({ data: [], error: null }) : () => chain() }); }
const rpcFor = (mode: string) => async (name: string) => {
  if (name === "get_sports_automation_mode") return { data: [{ mode, daily_quota: 25, version: 2, updated_at: "2026-11-28T08:00:00Z", scan_interval_hours: 4, posts_per_scan: 3, last_scan_at: null }], error: null };
  if (name === "list_sports_automation_events") return { data: [{ from_mode: "semi", to_mode: mode, daily_quota: 25, created_at: "2026-11-28T08:00:00Z" }], error: null };
  return { data: mode === "auto" ? [{ starts_at: "2026-11-28T08:00:00Z", ends_at: null, persistent: true, max_per_slot: 10, max_per_window: 40, max_per_day: 25 }] : [], error: null };
};

it("shows the real mode, quota and audit log and restricts controls to Owner/Admin", async () => {
  mocks.rpc.mockImplementation(rpcFor("auto"));
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "Tin bóng đá" }, error: null }) }) }) }) }));
  const input = { params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) };

  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "owner" } });
  const owner = renderToStaticMarkup(await AutomationPage(input as never));
  expect(owner).toContain("25 bài mỗi ngày");
  expect(owner).toContain("Auto Publish");
  expect(owner).toContain("Semi Publish");
  expect(owner).toContain("SEMI → AUTO");
  expect(owner).toContain("Emergency Stop");
  expect(owner).toContain("Dừng khẩn cấp (Off)");
  expect(owner).toContain("Tối đa 3 bài mỗi lượt quét");
  expect(owner).toContain("mỗi 4 giờ");
  expect(owner).toMatch(/name="scanIntervalHours"[^>]*value="4"/);
  expect(owner).toMatch(/name="postsPerScan"[^>]*value="3"/);
  expect(owner).toContain("Auto Post");
  expect(owner).toContain("Phương thức xuất bản");
  expect(owner).toContain("Tiêu chuẩn xuất bản");
  expect(owner).toContain("Lịch sử thao tác");
  expect(owner).toContain("Threshold (0–10)");
  expect(owner).toContain("Fallback mode");
  expect(owner).toMatch(/data-testid="mode-form"[\s\S]*>Lưu<\/button>/);
  expect(owner).toMatch(/data-testid="scoring-form"[\s\S]*>Lưu<\/button>/);

  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "member" } });
  const member = renderToStaticMarkup(await AutomationPage(input as never));
  expect(member).not.toContain("Dừng khẩn cấp (Off)");
  expect(member).not.toContain("data-testid=\"mode-form\"");
});

it("keeps an explicit Semi mode (never Auto) and hides Emergency Stop when not in Auto", async () => {
  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_mode"
    ? { data: [{ mode: "semi", daily_quota: 40, version: 0, updated_at: null, scan_interval_hours: 2, posts_per_scan: 2, last_scan_at: null }], error: null } : { data: [], error: null });
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: null, error: null }) }) }) }) }));
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "admin" } });
  const html = renderToStaticMarkup(await AutomationPage({ params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) } as never));
  expect(html).toContain("Chờ duyệt trước khi gửi");
  expect(html).not.toContain("Emergency Stop");
});

it("fails safe to Off when the mode configuration is missing", async () => {
  mocks.rpc.mockImplementation(async () => ({ data: [], error: null }));
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: null, error: null }) }) }) }) }));
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "admin" } });
  const html = renderToStaticMarkup(await AutomationPage({ params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) } as never));
  expect(html).toContain("Đã tắt");
  expect(html).not.toContain("Emergency Stop");
  expect(html).toContain("30/25/25/20");
});

it("FN10: shows at most the 5 newest operation events, newest first, even for identical timestamps", async () => {
  const base = rpcFor("semi");
  const events = Array.from({ length: 8 }, (_, i) => ({ from_mode: "off", to_mode: "semi", daily_quota: 20 + i, created_at: i < 2 ? "2026-11-28T08:00:00Z" : `2026-11-2${8 - i}T08:00:00Z` }));
  mocks.rpc.mockImplementation(async (name: string) => name === "list_sports_automation_events" ? { data: events, error: null } : base(name));
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "Tin bóng đá" }, error: null }) }) }) }) }));
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "owner" } });
  const html = renderToStaticMarkup(await AutomationPage({ params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) } as never));
  const log = html.match(/football-mode-log">([\s\S]*?)<\/ul>/)?.[1] ?? "";
  expect(log.match(/<li/g)).toHaveLength(5);
  expect(log).toContain("20/ngày");
  expect(log).toContain("24/ngày");
  expect(log).not.toContain("25/ngày");
});

it("FN10: empty history keeps the placeholder", async () => {
  const base = rpcFor("semi");
  mocks.rpc.mockImplementation(async (name: string) => name === "list_sports_automation_events" ? { data: [], error: null } : base(name));
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "Tin bóng đá" }, error: null }) }) }) }) }));
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "owner" } });
  const html = renderToStaticMarkup(await AutomationPage({ params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) } as never));
  expect(html).toContain("Chưa có thay đổi chế độ nào.");
});

it("FN12 Live Monitor shows real recorded data, unknown states, and keeps every existing control", async () => {
  const NOW = "2026-11-29T10:00:00Z";
  const monitor = (runs: unknown[]) => ({ server_now: NOW, confirmed_today: 4, attempts_today: 5, scan_status: "done", scan_retries: 0, runs });
  const run = { id: "r1", kind: "scan", configured_mode: "auto", scan_seq: 7, is_retry: false, stage: "draft", started_at: "2026-11-29T09:58:00Z",
    heartbeat_at: "2026-11-29T09:59:50Z", finished_at: null, outcome: null, reason: null, counters: { collected: 31, assessed: 9 },
    feeds: [{ feed_index: 9, state: "ok", duration_ms: 420, accepted_count: 12 }, { feed_index: 10, state: "failed", duration_ms: 8000, accepted_count: null }],
    events: [{ at: "2026-11-29T09:58:30Z", stage: "filter", code: "no_new_candidates", data: {} }] };
  const input = { params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) };
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "owner" } });
  const base = rpcFor("auto");
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "x" }, error: null }) }) }) }) }));

  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_monitor" ? { data: monitor([run]), error: null } : base(name));
  const html = renderToStaticMarkup(await AutomationPage(input as never));
  expect(html).toContain('data-status="running"');
  expect(html).toContain("4 / 25");
  expect(html).toContain("RSS nhận được");
  expect(html).toContain("Thanh Niên");
  expect(html).toContain("Lỗi: không rõ nguyên nhân");
  expect(html).not.toContain("Đang tải…"); // collect is over: unsettled sources are "not recorded", never faked as fetching
  expect(html).toContain("Chưa ghi nhận");
  expect(html).toMatch(/data-testid="current-scan"[\s\S]*data-source=/); // sources visible in the current run, not only in history
  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_monitor" ? { data: monitor([{ ...run, stage: "collect" }]), error: null } : base(name));
  expect(renderToStaticMarkup(await AutomationPage(input as never))).toContain("Đang tải…");
  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_monitor" ? { data: monitor([run]), error: null } : base(name));
  expect(html).toContain("(giờ Dubai)"); expect(html).not.toContain("Ho_Chi_Minh");
  expect(html).toMatch(/football-mode-limits">[\s\S]*Daily Limit[\s\S]*Scan Interval[\s\S]*Posts per Scan[\s\S]*<\/div>\s*<button/);
  expect(html).not.toContain("Bài đã duyệt nhận"); // unmeasured counters are not shown as 0
  expect(html).toContain("Daily Limit"); expect(html).toContain("Emergency Stop"); expect(html).toContain("Lịch sử thao tác");
  expect(html.indexOf("Live Monitor")).toBeLessThan(html.indexOf("Phương thức xuất bản"));

  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_monitor" ? { data: null, error: { message: "x" } } : base(name));
  const broken = renderToStaticMarkup(await AutomationPage(input as never));
  expect(broken).toContain("Không đọc được dữ liệu giám sát");
  expect(broken).toContain("Phương thức xuất bản");

  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_monitor" ? { data: monitor([]), error: null } : base(name));
  expect(renderToStaticMarkup(await AutomationPage(input as never))).toContain("Chưa có dữ liệu chạy");
});

it("FN12-D Publication Analytics: confirmed vs quota attempts, explicit unmeasured/no-history labels, chart from stored scans, read failure isolated", async () => {
  const NOW = "2026-11-29T10:00:00Z";
  const day = (over: Record<string, unknown>) => ({ day: "2026-11-29", confirmed: 3, attempts: 5, failed: 1, uncertain: 0, sending: 1, scans: 2, scans_finished: 2, outcomes: { completed: 2 }, coverage: "partial",
    counters: { drafted: { sum: 6, runs: 2 }, semanticDuplicates: { sum: 1, runs: 2 } }, ...over });
  const analytics = { server_now: NOW, time_zone: "Asia/Dubai", telemetry_since: "2026-11-28T06:00:00Z",
    days: [day({}), day({ day: "2026-11-28", confirmed: 2, attempts: 2, failed: 0, sending: 0, coverage: "partial", counters: {} }),
      day({ day: "2026-11-27", confirmed: 1, attempts: 1, failed: 0, sending: 0, scans: 0, scans_finished: 0, outcomes: {}, coverage: "none", counters: {} })],
    scans: [{ id: "s2", scan_seq: 8, is_retry: false, started_at: "2026-11-29T08:00:00Z", finished_at: "2026-11-29T08:02:00Z", outcome: "completed", counters: {}, confirmed: 2, failed: 1, uncertain: 0, sending: 0 },
      { id: "s1", scan_seq: 7, is_retry: true, started_at: "2026-11-29T06:00:00Z", finished_at: null, outcome: null, counters: {}, confirmed: 0, failed: 0, uncertain: 0, sending: 0 }] };
  const input = { params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) };
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "owner" } });
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "x" }, error: null }) }) }) }) }));
  const base = rpcFor("auto");
  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_publication_analytics" ? { data: analytics, error: null } : base(name));
  const html = renderToStaticMarkup(await AutomationPage(input as never));
  expect(html).toContain('data-testid="publication-analytics"');
  expect(html).toMatch(/data-day="2026-11-29"[\s\S]*data-field="confirmed">3 \/ 25[\s\S]*data-field="attempts">5/); // confirmed vs quota attempts, separate columns
  expect(html).toContain("Không có dữ liệu lịch sử cho ngày này"); // coverage none, explicit
  expect(html).toMatch(/data-counter="drafted" data-measured="yes"/);
  expect(html).toMatch(/data-counter="imagesRejected" data-measured="no"[\s\S]*?Chưa đo/); // unmeasured is not 0
  expect(html).toContain("không phải các nhóm loại trừ nhau");
  expect(html).toMatch(/data-scan="s1"[\s\S]*data-scan="s2"/); // chart is chronological, one bar per stored scan
  expect(html).toContain("2 thành công, 1 lỗi");
  expect(html.indexOf("Phương thức xuất bản")).toBeLessThan(html.indexOf("Thống kê xuất bản")); // R3: Live Monitor group precedes Analytics group
  expect(html).toContain("Daily Limit"); expect(html).toContain("Emergency Stop");

  mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_publication_analytics" ? { data: null, error: { message: "x" } } : base(name));
  const broken = renderToStaticMarkup(await AutomationPage(input as never));
  expect(broken).toContain("Không đọc được dữ liệu thống kê");
  expect(broken).toContain("Phương thức xuất bản");
});

it("FN12-R3: two ordered groups with icon headings, no redundant current-mode card, mode/status truth, mobile CSS", async () => {
  const NOW = "2026-11-29T10:00:00Z";
  const input = { params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) };
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "x" }, error: null }) }) }) }) }));
  const scanRun = (over: Record<string, unknown>) => ({ id: "r1", kind: "scan", configured_mode: "auto", scan_seq: 1, is_retry: false, stage: "draft", started_at: "2026-11-29T09:58:00Z",
    heartbeat_at: "2026-11-29T09:59:50Z", finished_at: null, outcome: null, reason: null, counters: {}, feeds: [], events: [], ...over });
  const withMonitor = (mode: string, runs: unknown[]) => { const base = rpcFor(mode);
    mocks.rpc.mockImplementation(async (name: string) => name === "get_sports_automation_monitor" ? { data: { server_now: NOW, confirmed_today: 1, attempts_today: 1, scan_status: "done", scan_retries: 0, runs }, error: null } : base(name)); };

  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "owner" } });
  withMonitor("auto", []);
  const html = renderToStaticMarkup(await AutomationPage(input as never));
  const at = (text: string) => html.indexOf(text);
  const order = ["Live Monitor", "Trạng thái vận hành", "Tiêu chuẩn xuất bản", "Phương thức xuất bản", "Analytics", "Thống kê xuất bản", "Lịch sử thao tác"].map((t) => at(`>${t}</h`) >= 0 ? at(`>${t}</h`) : at(`${t}</h`));
  expect(order.every((n) => n > 0)).toBe(true);
  expect([...order].sort((a, b) => a - b)).toEqual(order);
  expect(html).not.toContain("Chế độ hiện tại");
  expect(html).not.toContain("Cấu hình chấm điểm</h");
  expect(html).toMatch(/<h2[^>]*id="group-live-monitor"[^>]*><svg[^>]*lucide-monitor-dot[^>]*aria-hidden="true"/);
  expect(html).toMatch(/<h2[^>]*id="group-analytics"[^>]*><svg[^>]*lucide-chart-column[^>]*aria-hidden="true"/);
  for (const [icon, title] of [["lucide-activity", "Trạng thái vận hành"], ["lucide-sliders-horizontal", "Tiêu chuẩn xuất bản"], ["lucide-send", "Phương thức xuất bản"], ["lucide-chart-no-axes-combined", "Thống kê xuất bản"], ["lucide-history", "Lịch sử thao tác"]])
    expect(html).toMatch(new RegExp(`<h3[^>]*><svg[^>]*${icon}[^>]*aria-hidden="true"[^>]*>[\\s\\S]*?</svg>${title}</h3>`));
  expect(html).not.toContain("Hiệu suất nguồn RSS"); expect(html).not.toContain("Chất lượng nội dung"); // deferred roadmap: no placeholders
  // mode info now lives in the monitor; emergency stop stays next to the mode controls
  expect(html).toContain("Đang tự đăng"); expect(html).toContain("liên tục từ");
  expect(html).toContain("Tối đa 3 bài mỗi lượt quét"); expect(html).toContain("tối đa 25 bài mỗi ngày");
  expect(html.indexOf("Dừng khẩn cấp (Off)")).toBeGreaterThan(at("Phương thức xuất bản</h3>"));
  expect(html.indexOf("Dừng khẩn cấp (Off)")).toBeLessThan(at("id=\"group-analytics\""));
  expect(html).toContain('data-status="no-data"'); expect(html).toContain("Chưa có dữ liệu chạy");

  // configured mode differs from the last scan's mode: shown, never silently merged
  withMonitor("semi", [scanRun({ finished_at: "2026-11-29T09:59:00Z", outcome: "completed" })]);
  const mismatch = renderToStaticMarkup(await AutomationPage(input as never));
  expect(mismatch).toContain('data-mismatch="yes"'); expect(mismatch).toContain("Khác cấu hình hiện tại");

  // Off + unfinished heartbeating run: stop in progress, not a plain "Đã tắt"
  withMonitor("off", [scanRun({})]);
  const stopping = renderToStaticMarkup(await AutomationPage(input as never));
  expect(stopping).toContain('data-status="stopping"'); expect(stopping).toContain("Đang dừng");
  // Off + nothing running: one concise badge, no "Off — không chạy"
  withMonitor("off", [scanRun({ finished_at: "2026-11-29T09:59:00Z", outcome: "completed", configured_mode: "off" })]);
  const off = renderToStaticMarkup(await AutomationPage(input as never));
  expect(off).toContain('data-status="off"'); expect(off).not.toContain("Off — không chạy");
  // stale run while Auto stays truthful
  withMonitor("auto", [scanRun({ heartbeat_at: "2026-11-29T09:00:00Z" })]);
  expect(renderToStaticMarkup(await AutomationPage(input as never))).toContain("Mất heartbeat");

  // roles: member sees monitor/analytics/history but no controls
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role: "member" } });
  withMonitor("auto", []);
  const member = renderToStaticMarkup(await AutomationPage(input as never));
  expect(member).toContain("Trạng thái vận hành"); expect(member).toContain("Lịch sử thao tác");
  expect(member).not.toContain("Dừng khẩn cấp (Off)"); expect(member).not.toContain('data-testid="mode-form"');
});

it("FN12-R3: CSS keeps three equal desktop columns, stacks on mobile, and uses theme tokens for groups", async () => {
  const css = (await import("node:fs")).readFileSync("src/app/globals.css", "utf8");
  expect(css).toMatch(/\.football-mode-limits \{[^}]*grid-template-columns: repeat\(3, minmax\(0, 1fr\)\)/);
  expect(css).toMatch(/@media \(max-width: \d+px\) \{[\s\S]*?\.football-mode-limits \{ grid-template-columns: 1fr; \}/);
  expect(css).toMatch(/\.football-group \{[^}]*var\(--border\)/);
  expect(css).not.toMatch(/\.football-group[^{]*\{[^}]*#[0-9a-f]{3,6}/i);
});

it("CP04.1 route selection: Owner-only control, locked unless Off, absent for Admin/Member", async () => {
  mocks.from.mockImplementation(() => ({ select: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { name: "Tin bóng đá" }, error: null }) }) }) }) }));
  const input = { params: Promise.resolve({ workspaceId: "workspace-1" }), searchParams: Promise.resolve({}) };
  const render = async (role: string, mode: string) => {
    mocks.rpc.mockImplementation(rpcFor(mode));
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Sports", role } });
    return renderToStaticMarkup(await AutomationPage(input as never));
  };
  for (const mode of ["auto", "semi"]) {
    const locked = await render("owner", mode);
    expect(locked).toContain('data-testid="route-form"');
    expect(locked).toMatch(/<select name="channelId"[^>]*disabled/);
    expect(locked).toMatch(/<button[^>]*value="dynamic"[^>]*disabled/);
  }
  const off = await render("owner", "off");
  expect(off).toContain('data-testid="route-form"');
  expect(off).not.toMatch(/<select name="channelId"[^>]*disabled/);
  expect(off).not.toMatch(/<button[^>]*value="dynamic"[^>]*disabled/);
  for (const role of ["admin", "member"]) {
    const html = await render(role, "off");
    expect(html).not.toContain('data-testid="route-form"');
    expect(html).not.toContain("Tuyến gửi Telegram");
  }
  expect(off).not.toContain("vẫn bị khóa");
});
