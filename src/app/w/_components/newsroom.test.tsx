import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { parseNewsroomQuery } from "@/lib/sports-news/newsroom-query";
import { NewsroomFilters, NewsroomList, NewsroomPager } from "./newsroom";

const row = (over = {}) => ({
  source_url: "https://tuoitre.vn/a.htm", project_id: "7c100000-0000-0000-0000-000000000001", host: "tuoitre.vn", title: "Tin A", score: 8.2, created_at: "2026-12-03T21:30:00Z",
  post_id: "11111111-1111-4111-8111-111111111111", has_image: true, event_key: null,
  evidence: { reason: "Trận lớn", decision: "threshold_met", rubricVersion: "sports-v2", threshold: 7, components: [{ label: "Giải đấu", value: 9 }], freshness: 6, publishedAt: null },
  publication: [{ key: "sent" as const, label: "Đã gửi" }],
  dedup: [{ decision: "duplicate" as const, source_url: "https://thanhnien.vn/b.htm", created_at: "2026-12-03T22:00:00Z", reasons: [{ code: "same_team_pair" }], role: "skipped_duplicate" as const }],
  publicationComplete: true, dedupTotal: 1, dedupComplete: true,
  ...over,
});

it("renders thumbnail URL (small route, lazy), Dubai time, score evidence, dedup history and publication status", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ rows: [row()], hasOlder: false, hasNewer: false, atFirstPage: true }} />);
  expect(html).toContain('src="/api/sports-news/thumb/11111111-1111-4111-8111-111111111111"');
  expect(html).toContain('loading="lazy"');
  expect(html).not.toContain("/api/sports-news/image/");
  expect(html).toContain("04/12 01:30");
  expect(html).toContain("Đã gửi");
  expect(html).toContain("Giải đấu");
  expect(html).toContain("Cùng cặp đội");
  expect(html).toContain("Tin trùng đã bỏ qua");
});

it("honest fallbacks: no image, no assessment, no request, no dedup", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ atFirstPage: true, hasOlder: false, hasNewer: false, rows: [row({ has_image: false, evidence: null, publication: [], dedup: [], dedupTotal: 0 })] }} />);
  expect(html).toContain("Không ảnh");
  expect(html).not.toContain("<img");
  expect(html).not.toContain("cp-thumb");
  expect(html).toContain("Chưa có dữ liệu chấm điểm");
  expect(html).toContain("Chưa có yêu cầu xuất bản");
  expect(html).toContain("Không có bản ghi trùng/nối tiếp");
});

it("a row without a draft says so instead of showing a status", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ atFirstPage: true, hasOlder: false, hasNewer: false, rows: [row({ post_id: null, has_image: false, publication: [] })] }} />);
  expect(html).toContain("Chưa tạo bản nháp");
});

it("empty states and keyset pager (older/newer cursors, no page numbers)", () => {
  expect(renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ rows: [], hasOlder: false, hasNewer: false, atFirstPage: true }} />)).toContain("Không có tin nào khớp bộ lọc trong phạm vi đang xem");
  const { query } = parseNewsroomQuery({ q: "salah" });
  const rows = [row(), row({ source_url: "https://tuoitre.vn/z.htm", created_at: "2026-12-03T20:00:00.5+00:00" })];
  const html = renderToStaticMarkup(<NewsroomPager base="/n" query={query} page={{ rows, hasOlder: true, hasNewer: true, atFirstPage: false }} />);
  expect(html).toContain(`href="/n?q=salah&amp;cursor=n.`);
  expect(html).toContain(`href="/n?q=salah&amp;cursor=o.`);
  expect(html).not.toContain("Trang ");
  const olderOnly = renderToStaticMarkup(<NewsroomPager base="/n" query={query} page={{ rows, hasOlder: true, hasNewer: false, atFirstPage: true }} />);
  expect(olderOnly).toContain('aria-disabled="true">Mới hơn');
  expect(renderToStaticMarkup(<NewsroomPager base="/n" query={parseNewsroomQuery({}).query} page={{ rows, hasOlder: false, hasNewer: false, atFirstPage: true }} />)).toBe("");
});

it("filter form is a labelled GET form with a visible window; clear link only when non-default; no score/sort controls", () => {
  const active = renderToStaticMarkup(<NewsroomFilters action="/n" query={parseNewsroomQuery({ q: "x", status: "failed" }).query} />);
  expect(active).toContain('method="get"');
  expect(active).toContain('value="x"');
  expect(active).toContain("Xoá lọc");
  const plain = renderToStaticMarkup(<NewsroomFilters action="/n" query={parseNewsroomQuery({}).query} />);
  expect(plain).not.toContain("Xoá lọc");
  expect(plain).toContain("7 ngày gần nhất");
  expect(plain).not.toContain('name="min"');
  expect(plain).not.toContain('name="sort"');
  expect(renderToStaticMarkup(<NewsroomFilters action="/n" query={parseNewsroomQuery({ days: "30" }).query} />)).toContain("Xoá lọc");
});

it("never shows truncated batches as complete", () => {
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ atFirstPage: true, hasOlder: false, hasNewer: false, rows: [row({ publication: [], publicationComplete: false, dedup: [], dedupTotal: 0, dedupComplete: false })] }} />);
  expect(html).toContain("Trạng thái chưa đầy đủ");
  expect(html).not.toContain("Chưa có yêu cầu xuất bản");
  expect(html).toContain("Chưa tải được đầy đủ lịch sử trùng");
  expect(html).not.toContain("Không có bản ghi trùng/nối tiếp");
  const more = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ atFirstPage: true, hasOlder: false, hasNewer: false, rows: [row({ dedupTotal: 9 })] }} />);
  expect(more).toContain("Hiển thị 1/9 bản ghi mới nhất");
});

it("compact row: one Dubai label in the list header, short accessible actions, thumbnail only for stored assets", () => {
  const rows = [
    row(),
    row({ source_url: "https://tuoitre.vn/b.htm", has_image: false }), // draft exists, no stored asset
    row({ source_url: "https://tuoitre.vn/c.htm", post_id: null, has_image: false, publication: [] }), // no draft, no asset
    row({ source_url: "https://tuoitre.vn/d.htm", post_id: null, has_image: true, publication: [] }), // inconsistent: asset flag without post id => no request
  ];
  const html = renderToStaticMarkup(<NewsroomList workspaceId="w" page={{ rows, hasOlder: false, hasNewer: false, atFirstPage: true }} />);
  expect(html.match(/\(Dubai\)/g) ?? []).toHaveLength(0);
  expect(html.match(/Giờ hiển thị: Dubai/g)).toHaveLength(1);
  expect(html.match(/<img/g)).toHaveLength(1);
  expect(html).toContain('width="48"');
  expect(html.match(/>Chi tiết</g)).toHaveLength(2);
  expect(html.match(/>Bài gốc/g)).toHaveLength(4);
  expect(html).toContain('aria-label="Chi tiết: Tin A"');
  expect(html).toContain("Chưa tạo bản nháp");
});
