import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { parseNewsroomQuery } from "@/lib/sports-news/newsroom-query";
import { NewsroomFilters, NewsroomList, NewsroomPager } from "./newsroom";

const row = (over = {}) => ({
  source_url: "https://tuoitre.vn/a.htm", host: "tuoitre.vn", title: "Tin A", score: 8.2, created_at: "2026-12-03T21:30:00Z",
  post_id: "11111111-1111-4111-8111-111111111111", has_image: true, event_key: null,
  evidence: { reason: "Trận lớn", decision: "threshold_met", rubricVersion: "sports-v2", threshold: 7, components: [{ label: "Giải đấu", value: 9 }], freshness: 6, publishedAt: null },
  publication: [{ key: "sent" as const, label: "Đã gửi" }],
  dedup: [{ decision: "duplicate" as const, source_url: "https://thanhnien.vn/b.htm", created_at: "2026-12-03T22:00:00Z", reasons: [{ code: "same_team_pair" }], role: "skipped_duplicate" as const }],
  publicationComplete: true, dedupTotal: 1, dedupComplete: true,
  ...over,
});

it("renders thumbnail URL (small route, lazy), Dubai time, score evidence, dedup history and publication status", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ rows: [row()], hasNext: false, page: 1 }} />);
  expect(html).toContain('src="/api/sports-news/thumb/11111111-1111-4111-8111-111111111111"');
  expect(html).toContain('loading="lazy"');
  expect(html).not.toContain("/api/sports-news/image/");
  expect(html).toContain("04/12 01:30 (Dubai)");
  expect(html).toContain("Đã gửi");
  expect(html).toContain("Giải đấu");
  expect(html).toContain("Cùng cặp đội");
  expect(html).toContain("Tin trùng đã bỏ qua");
});

it("honest fallbacks: no image, no assessment, no request, no dedup", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ page: 1, hasNext: false, rows: [row({ has_image: false, evidence: null, publication: [], dedup: [], dedupTotal: 0 })] }} />);
  expect(html).toContain('aria-label="Không có ảnh"');
  expect(html).not.toContain("<img");
  expect(html).toContain("Chưa có dữ liệu chấm điểm");
  expect(html).toContain("Chưa có yêu cầu xuất bản");
  expect(html).toContain("Không có bản ghi trùng/nối tiếp");
});

it("a row without a draft says so instead of showing a status", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ page: 1, hasNext: false, rows: [row({ post_id: null, has_image: false, publication: [] })] }} />);
  expect(html).toContain("Chưa tạo bản nháp");
});

it("empty states and pager", () => {
  expect(renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ rows: [], hasNext: false, page: 1 }} />)).toContain("Không có tin nào khớp bộ lọc");
  const { query } = parseNewsroomQuery({ q: "salah", page: "2" });
  const html = renderToStaticMarkup(<NewsroomPager base="/n" query={query} page={{ rows: [], hasNext: true, page: 2 }} />);
  expect(html).toContain('href="/n?q=salah"');
  expect(html).toContain('href="/n?q=salah&amp;page=3"');
  expect(renderToStaticMarkup(<NewsroomPager base="/n" query={parseNewsroomQuery({}).query} page={{ rows: [], hasNext: false, page: 1 }} />)).toBe("");
});

it("filter form is a labelled GET form that shows current values and a clear link only when active", () => {
  const active = renderToStaticMarkup(<NewsroomFilters action="/n" query={parseNewsroomQuery({ q: "x", status: "failed", min: "7" }).query} />);
  expect(active).toContain('method="get"');
  expect(active).toContain('value="x"');
  expect(active).toContain("Xoá lọc");
  expect(renderToStaticMarkup(<NewsroomFilters action="/n" query={parseNewsroomQuery({}).query} />)).not.toContain("Xoá lọc");
});

it("never shows truncated batches as complete", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ page: 1, hasNext: false, rows: [row({ publication: [], publicationComplete: false, dedup: [], dedupTotal: 0, dedupComplete: false })] }} />);
  expect(html).toContain("Trạng thái chưa đầy đủ");
  expect(html).not.toContain("Chưa có yêu cầu xuất bản");
  expect(html).toContain("Chưa tải được đầy đủ lịch sử trùng");
  expect(html).not.toContain("Không có bản ghi trùng/nối tiếp");
  const more = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ page: 1, hasNext: false, rows: [row({ dedupTotal: 9 })] }} />);
  expect(more).toContain("Hiển thị 1/9 bản ghi mới nhất");
});
