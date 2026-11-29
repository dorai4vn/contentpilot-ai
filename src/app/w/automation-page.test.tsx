import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), rpc: vi.fn(), from: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/sports-news/control-target", () => ({ sportsControlTarget: () => ({
  workspaceId: "workspace-1", projectId: "project-1", destinationId: "destination-1",
}) }));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ rpc: mocks.rpc, from: mocks.from }) }));
vi.mock("@/app/w/[workspaceId]/automation/actions", () => ({
  setAutomationMode: vi.fn(), emergencyStop: vi.fn(), saveScoring: vi.fn(), resetScoring: vi.fn(),
}));

import AutomationPage from "./[workspaceId]/automation/page";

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
