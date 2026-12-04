import { ArrowUpRight, ChevronLeft, ChevronRight, Search } from "lucide-react";
import Link from "next/link";

import { DEDUP_REASON_LABELS, decisionLabel } from "@/lib/sports-news/newsroom-model";
import {
  NEWSROOM_SOURCES, NEWSROOM_STATUSES, STATUS_LABELS, newsroomHref, type NewsroomQuery,
} from "@/lib/sports-news/newsroom-query";
import { formatDubaiStamp } from "@/lib/sports-news/dubai-time";
import type { NewsroomPage } from "../_lib/football-news";
import { NewsroomThumb } from "./newsroom-thumb";

const stamp = (iso: string) => {
  const t = Date.parse(iso);
  return Number.isFinite(t) ? `${formatDubaiStamp(t)} (Dubai)` : "—";
};

/** GET form: filters live in the URL, work without JS, and every submit resets to page 1. */
export function NewsroomFilters({ query, action }: { query: NewsroomQuery; action: string }) {
  const active = query.q || query.source || query.from || query.to || query.minScore !== null || query.maxScore !== null || query.status || query.sort !== "newest";
  return (
    <form method="get" action={action} className="cp-filters" role="search" aria-label="Lọc tin">
      <label className="cp-field cp-field-wide"><span>Tìm kiếm</span>
        <span className="cp-search"><Search size={14} aria-hidden="true" /><input type="search" name="q" defaultValue={query.q ?? ""} maxLength={80} placeholder="Tiêu đề hoặc liên kết" /></span></label>
      <label className="cp-field"><span>Nguồn</span>
        <select name="source" defaultValue={query.source ?? ""}><option value="">Tất cả</option>{NEWSROOM_SOURCES.map((s) => <option key={s.host} value={s.host}>{s.name} ({s.host})</option>)}</select></label>
      <label className="cp-field"><span>Từ ngày (Dubai)</span><input type="date" name="from" defaultValue={query.from ?? ""} /></label>
      <label className="cp-field"><span>Đến ngày (Dubai)</span><input type="date" name="to" defaultValue={query.to ?? ""} /></label>
      <label className="cp-field cp-field-narrow"><span>Điểm từ</span><input type="number" name="min" min={0} max={10} step={0.1} defaultValue={query.minScore ?? ""} /></label>
      <label className="cp-field cp-field-narrow"><span>Điểm đến</span><input type="number" name="max" min={0} max={10} step={0.1} defaultValue={query.maxScore ?? ""} /></label>
      <label className="cp-field"><span>Xuất bản</span>
        <select name="status" defaultValue={query.status ?? ""}><option value="">Tất cả</option>{NEWSROOM_STATUSES.map((s) => <option key={s} value={s}>{STATUS_LABELS[s]}</option>)}</select></label>
      <label className="cp-field"><span>Sắp xếp</span>
        <select name="sort" defaultValue={query.sort}><option value="newest">Mới nhất</option><option value="score">Điểm cao nhất</option></select></label>
      <div className="cp-filter-actions">
        <button type="submit" className="football-action">Lọc</button>
        {active ? <Link href={action} className="cp-clear">Xoá lọc</Link> : null}
      </div>
    </form>
  );
}

export function NewsroomList({ page, workspaceId }: { page: NewsroomPage; workspaceId: string }) {
  if (!page.rows.length) {
    return <div className="football-empty">{page.page > 1 ? "Không còn tin ở trang này." : "Không có tin nào khớp bộ lọc."}</div>;
  }
  return (
    <ul className="football-news-list" aria-label="Danh sách tin">
      {page.rows.map((row) => (
        <li key={row.source_url} className="cp-news-row">
          <NewsroomThumb postId={row.post_id} hasImage={row.has_image} title={row.title} />
          <div className="football-news-main">
            <div className="football-news-meta">
              <time dateTime={row.created_at}>{stamp(row.created_at)}</time><span aria-hidden="true">·</span><span>{row.host}</span>
            </div>
            <h2>{row.post_id ? <Link href={`/w/${workspaceId}/posts/${row.post_id}`}>{row.title}</Link> : row.title}</h2>
            <div className="cp-badges" aria-label="Trạng thái xuất bản">
              {row.post_id === null ? <span className="cp-badge">Chưa tạo bản nháp</span>
                : row.publication.length ? row.publication.map((b) => <span key={b.key} className={`cp-badge cp-badge-${b.key}`}>{b.label}</span>)
                  : row.publicationComplete ? <span className="cp-badge">Chưa có yêu cầu xuất bản</span> : null}
              {row.post_id !== null && !row.publicationComplete ? <span className="cp-badge cp-badge-warn" title="Trang này có quá nhiều bản ghi xuất bản; trạng thái hiển thị có thể thiếu.">Trạng thái chưa đầy đủ</span> : null}
            </div>
            <details className="cp-evidence">
              <summary>Bằng chứng điểm &amp; lịch sử trùng{row.dedupTotal ? ` (${row.dedupTotal})` : ""}{row.dedupComplete ? "" : " — chưa đầy đủ"}</summary>
              <Evidence row={row} />
            </details>
            <a href={row.source_url} target="_blank" rel="noopener noreferrer" className="football-source-link">Bài gốc <ArrowUpRight size={14} aria-hidden="true" /></a>
          </div>
          <div className="football-score" aria-label={`Điểm ${row.score} trên 10`}><strong>{row.score}</strong><span>/10</span></div>
        </li>
      ))}
    </ul>
  );
}

function Evidence({ row }: { row: NewsroomPage["rows"][number] }) {
  const ev = row.evidence;
  return (
    <div className="cp-evidence-body">
      {ev ? (
        <>
          <p><strong>Điểm {row.score}/10</strong>{decisionLabel(ev.decision) ? ` · ${decisionLabel(ev.decision)}` : ""}{ev.threshold !== null ? ` · ngưỡng ${ev.threshold}` : ""}{ev.rubricVersion ? ` · ${ev.rubricVersion}` : ""}</p>
          {ev.components.length || ev.freshness !== null ? (
            <dl className="cp-components">
              {ev.components.map((c) => <div key={c.label}><dt>{c.label}</dt><dd>{c.value}</dd></div>)}
              {ev.freshness !== null ? <div><dt>Độ mới</dt><dd>{ev.freshness}</dd></div> : null}
            </dl>
          ) : null}
          {ev.reason ? <p>{ev.reason}</p> : null}
          {ev.publishedAt ? <p className="football-news-meta">Nguồn đăng: {stamp(ev.publishedAt)}</p> : null}
        </>
      ) : <p>Chưa có dữ liệu chấm điểm cho tin này.</p>}
      <h3>Lịch sử trùng sự kiện</h3>
      {row.dedup.length ? (
        <ul>{row.dedup.map((d) => (
          <li key={`${d.source_url}-${d.decision}-${d.role}`}>
            <strong>{d.role === "skipped_duplicate" ? (d.decision === "follow_up" ? "Tin nối tiếp" : "Tin trùng đã bỏ qua") : (d.decision === "follow_up" ? "Tin này là tin nối tiếp" : "Tin này bị đánh dấu trùng")}</strong>{" "}
            <span className="football-news-meta">{stamp(d.created_at)} · {d.reasons.map((r) => DEDUP_REASON_LABELS[r.code] ?? r.code).join(" · ") || "không có lý do"}</span>
            {d.role === "skipped_duplicate" ? <> · <a href={d.source_url} target="_blank" rel="noopener noreferrer">{(() => { try { return new URL(d.source_url).hostname; } catch { return "nguồn"; } })()}</a></> : null}
          </li>
        ))}</ul>
      ) : row.dedupComplete ? <p>Không có bản ghi trùng/nối tiếp cho tin này.</p> : <p>Chưa tải được đầy đủ lịch sử trùng của trang này.</p>}
      {row.dedupTotal > row.dedup.length ? <p className="football-news-meta">Hiển thị {row.dedup.length}/{row.dedupTotal} bản ghi mới nhất.</p> : null}
      {row.dedup.length && !row.dedupComplete ? <p className="football-news-meta">Danh sách có thể thiếu bản ghi (giới hạn truy vấn).</p> : null}
    </div>
  );
}

export function NewsroomPager({ page, query, base }: { page: NewsroomPage; query: NewsroomQuery; base: string }) {
  if (page.page === 1 && !page.hasNext) return null;
  return (
    <nav className="cp-pager" aria-label="Phân trang">
      {page.page > 1 ? <Link rel="prev" href={newsroomHref(base, query, { page: page.page - 1 })}><ChevronLeft size={14} aria-hidden="true" /> Trước</Link> : <span aria-disabled="true">Trước</span>}
      <span aria-current="page">Trang {page.page}</span>
      {page.hasNext ? <Link rel="next" href={newsroomHref(base, query, { page: page.page + 1 })}>Sau <ChevronRight size={14} aria-hidden="true" /></Link> : <span aria-disabled="true">Sau</span>}
    </nav>
  );
}
