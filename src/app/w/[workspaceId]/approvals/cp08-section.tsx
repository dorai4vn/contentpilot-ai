import Link from "next/link";

import { listPendingApprovals } from "@/lib/channel-automation/approvals";

import { Card, EmptyState, Notice } from "../../_components/ui";
import { Cp08ApprovalList } from "./cp08-list";

/** CP08 Semi pending approvals (Phase 2 `cp08_approvals`, HUB managers via RLS). Rendered inside the existing "Bài chờ duyệt" page, view=cp08. */
export async function Cp08ApprovalsSection({ workspaceId, page }: { workspaceId: string; page: number }) {
  let data: Awaited<ReturnType<typeof listPendingApprovals>> | null = null;
  try { data = await listPendingApprovals(workspaceId, page); } catch { data = null; }
  const base = `/w/${workspaceId}/approvals?view=cp08`;
  return (
    <Card data-testid="cp08-approvals">
      <p className="mb-3 text-sm text-slate-600 dark:text-slate-400">Bài ở chế độ Semi chờ quản lý HUB duyệt đúng phiên bản. QC bắt buộc vẫn áp dụng; duyệt không gửi bài ngay.</p>
      {data === null ? <Notice tone="error" testId="cp08-error">Không tải được danh sách. Vui lòng tải lại trang.</Notice>
        : data.items.length === 0 && page === 1 ? <EmptyState title="Không có yêu cầu Semi chờ duyệt">Chỉ quản lý HUB mới thấy danh sách này.</EmptyState>
        : (
          <>
            <Cp08ApprovalList key={page} workspaceId={workspaceId} items={data.items} page={page} />
            <nav aria-label="Phân trang Semi" className="mt-4 flex items-center gap-3 text-sm" data-testid="cp08-pagination">
              {page > 1 ? <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" href={`${base}&page=${page - 1}`}>Trang trước</Link> : null}
              <span>Trang {page}</span>
              {data.hasMore ? <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" href={`${base}&page=${page + 1}`}>Trang sau</Link> : null}
            </nav>
          </>
        )}
    </Card>
  );
}
