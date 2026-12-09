import { Lock, SlidersHorizontal } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";

import { getHubRole, listChannels } from "@/lib/channels/queries";
import { currentRules, getProfile, listBrandAssignments, listProfiles, listRevisions, previewChannel, type ContentProfile } from "@/lib/content-profiles/queries";
import { SYSTEM_RULES } from "@/lib/content-profiles/system-rules";
import { SCOPES, type FieldResolution, type Scope } from "@/lib/content-profiles/types";
import { hubDisplayName } from "@/lib/hubs/display";
import { getHub } from "@/lib/hubs/queries";
import { pageSchema } from "@/lib/validation/channels";
import { uuidSchema } from "@/lib/validation/content";

import { Badge, Breadcrumbs, Card, EmptyState, Notice, PageHeader } from "../../../../_components/ui";
import { loadWorkspace, routeId } from "../../../../_lib/load";
import { BrandForm, CreateProfileForm, FIELD_LABELS, HubEditorialSwitch, ProfileEditor, ScopeLink } from "./profile-manager";

export const metadata: Metadata = { title: "Content Profiles" };

const SCOPE_LABEL: Record<Scope, string> = { hub: "HUB", platform: "Platform", brand: "Brand", channel: "Channel" };
const STATUS_TEXT: Record<FieldResolution["status"], string> = { value: "Giá trị", mandatory: "Bắt buộc (Owner)", disabled: "Đã tắt", disabled_all: "Tắt toàn bộ (Owner)", unset: "Chưa đặt" };
const VERIFICATION_TEXT = { verified: "Đã xác minh nguồn chính thức", adapter: "Giới hạn adapter hiện tại", internal: "Bảo vệ nội bộ", unverified: "[U] Chưa xác minh" } as const;
const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
const show = (v: unknown) => (v === undefined ? "—" : Array.isArray(v) ? v.join(", ") || "—" : String(v));

/**
 * Content Profiles of one HUB (CP05). Configuration only: nothing here publishes, queues or creates variants. Access = the database
 * (`hub_access_role`): Owner everywhere, Admin only in granted HUBs, Member read-only with a grant. No role => 404 (no hint).
 */
export default async function HubProfilesPage({ params, searchParams }: PageProps<"/w/[workspaceId]/hubs/[hubId]/profiles">) {
  const { workspaceId, hubId: hubParam } = await params;
  const sp = await searchParams;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/hubs/${hubParam}/profiles`);
  const hubId = routeId(hubParam);
  const role = await getHubRole(workspace.id, hubId);
  if (!role) notFound();
  const hub = await getHub(workspace.id, hubId);
  if (!hub) notFound();

  const canEdit = role === "manager"; // Admin manager grant or Owner; viewers/members are read-only
  const isOwner = workspace.role === "owner";
  const base = `/w/${workspace.id}/hubs/${hub.id}/profiles`;
  const scopeParam = first(sp.scope);
  const scope = (SCOPES as readonly string[]).includes(scopeParam ?? "") ? (scopeParam as Scope) : null;
  const page = pageSchema.parse(first(sp.page));
  const profileId = uuidSchema.safeParse(first(sp.profile));
  const channelParam = uuidSchema.safeParse(first(sp.channel));
  const sensitive = first(sp.sensitive) === "1";
  const hasImage = first(sp.image) === "1";

  const [{ items, hasMore }, hubProfiles, { items: channels }, brands] = await Promise.all([
    listProfiles(workspace.id, hub.id, { scope, page }),
    listProfiles(workspace.id, hub.id, { scope: "hub", page: 1 }),
    listChannels(workspace.id, hub.id, { page: 1 }),
    listBrandAssignments(workspace.id, hub.id),
  ]);
  const hubProfile = hubProfiles.items[0] ?? null;
  const hubRules = hubProfile ? await currentRules(workspace.id, hub.id, hubProfile) : null;
  const disabledAll = hubRules?.editorial_disabled === true;

  const selected = profileId.success ? await getProfile(workspace.id, hub.id, profileId.data) : null;
  const selectedRules = selected ? await currentRules(workspace.id, hub.id, selected) : null;
  const history = selected ? await listRevisions(workspace.id, hub.id, selected.id, 1) : null;
  const preview = channelParam.success ? await previewChannel(workspace.id, hub.id, channelParam.data, { hasImage, sensitiveTopic: sensitive }) : null;
  const activeChannels = channels.filter((c) => c.status === "active");
  const hubLabel = hubDisplayName(hub);
  const profileLabel = (p: ContentProfile) => p.scope === "platform" ? p.platform : p.scope === "brand" ? p.brandKey : p.scope === "channel" ? channels.find((c) => c.id === p.channelId)?.name ?? "Kênh" : "HUB";

  return (
    <div className="space-y-6" data-testid="hub-profiles-page">
      <div>
        <Breadcrumbs items={[{ label: hubLabel, href: `/w/${workspace.id}/hubs/${hub.id}` }, { label: "Content Profiles" }]} />
        <PageHeader icon={SlidersHorizontal} title="Content Profiles" titleTestId="profiles-title"
          description="Cấu hình giọng điệu, độ dài mục tiêu, emoji, hashtag, CTA theo HUB → Platform → Brand → Channel. Mỗi lần lưu tạo một revision bất biến." />
        <p className="mt-1 text-sm text-slate-600 dark:text-slate-300" data-testid="profiles-hub-context">HUB: {hubLabel}</p>
        <p className="mt-1 text-sm text-slate-600 dark:text-slate-300" data-testid="profiles-capability-note">
          Đây chỉ là cấu hình hồ sơ nội dung, không phải khả năng đăng bài. Hiện chỉ Telegram gửi tự động một kênh; Discord và Facebook Page mới ở mức kết nối/hồ sơ, chưa gửi trực tiếp.
          {!canEdit ? " Bạn chỉ có quyền xem." : ""}
        </p>
      </div>

      <Card className="space-y-3 p-4" data-testid="editorial-vs-system">
        <h2 className="text-base font-semibold">Quy tắc biên tập và quy tắc hệ thống</h2>
        <p className="text-sm text-slate-600 dark:text-slate-300"><strong>Biên tập</strong> (dữ liệu, có revision): Owner đặt bắt buộc, tắt từng rule hoặc tất cả, khôi phục mặc định; rule bắt buộc đang bật thắng các scope hẹp hơn.
          <strong> Hệ thống</strong> (cố định trong mã, có phiên bản chính sách): luôn thắng và không ai tắt được.</p>
        {isOwner ? <HubEditorialSwitch workspaceId={workspace.id} hubId={hub.id} disabled={disabledAll} expected={hubProfile?.currentRevision ?? 0} />
          : <p className="text-sm" data-testid="hub-editorial-state">{disabledAll ? "Owner đã tắt tất cả quy tắc biên tập của HUB này." : "Quy tắc biên tập đang bật theo từng rule."}</p>}
        <ul className="grid gap-1.5 sm:grid-cols-2" data-testid="system-rules" aria-label="Quy tắc hệ thống (khóa)">
          {SYSTEM_RULES.map((r) => (
            <li key={r.id} className="flex items-start gap-2 text-xs text-slate-600 dark:text-slate-300" data-testid={`system-rule-${r.id}`}>
              <Lock size={12} className="mt-0.5 shrink-0" aria-hidden /><span><Badge tone={r.verification === "unverified" ? "amber" : "neutral"}>{VERIFICATION_TEXT[r.verification]}</Badge> {r.summary}</span>
            </li>
          ))}
        </ul>
      </Card>

      <nav aria-label="Phạm vi hồ sơ" className="flex flex-wrap gap-2" data-testid="profile-scope-tabs">
        <ScopeLink href={base} active={scope === null}>Tổng quan</ScopeLink>
        {SCOPES.map((s) => <ScopeLink key={s} href={`${base}?scope=${s}`} active={scope === s}>{SCOPE_LABEL[s]}</ScopeLink>)}
      </nav>

      <Card className="space-y-3 p-4">
        <h2 className="text-base font-semibold">{scope ? `Hồ sơ ${SCOPE_LABEL[scope]}` : "Tất cả hồ sơ"}</h2>
        {items.length === 0 ? <EmptyState title="Chưa có hồ sơ">{canEdit ? "Tạo hồ sơ đầu tiên bên dưới." : "Quản lý HUB sẽ tạo hồ sơ khi cần."}</EmptyState> : (
          <ul className="divide-y divide-slate-200 dark:divide-slate-700" data-testid="profile-list">
            {items.map((p) => (
              <li key={p.id} className="flex flex-wrap items-center justify-between gap-2 py-2" data-testid={`profile-${p.id}`}>
                <span className="min-w-0 [overflow-wrap:anywhere]"><strong>{p.name}</strong> <Badge tone="indigo">{SCOPE_LABEL[p.scope]}: {profileLabel(p)}</Badge> <Badge>r{p.currentRevision}</Badge>{p.status === "archived" ? <> <Badge tone="amber">Đã lưu trữ</Badge></> : null}</span>
                <Link href={`${base}?${scope ? `scope=${scope}&` : ""}profile=${p.id}`} className="text-sm font-medium text-indigo-600 hover:underline">Mở</Link>
              </li>
            ))}
          </ul>
        )}
        {page > 1 || hasMore ? (
          <div className="flex gap-3 text-sm">
            {page > 1 ? <Link href={`${base}?${scope ? `scope=${scope}&` : ""}page=${page - 1}`} className="text-indigo-600 hover:underline">Trang trước</Link> : null}
            {hasMore ? <Link href={`${base}?${scope ? `scope=${scope}&` : ""}page=${page + 1}`} className="text-indigo-600 hover:underline">Trang sau</Link> : null}
          </div>
        ) : null}
        {canEdit ? <CreateProfileForm workspaceId={workspace.id} hubId={hub.id} isOwner={isOwner} channels={activeChannels.map((c) => ({ id: c.id, name: c.name, platform: c.platform }))} initialScope={scope ?? "platform"} /> : null}
      </Card>

      {profileId.success && !selected ? <Notice tone="warning">Không tìm thấy hồ sơ này trong HUB.</Notice> : null}
      {selected && selectedRules ? (
        <Card className="space-y-4 p-4" data-testid="profile-detail">
          <h2 className="text-base font-semibold">{selected.name} <Badge>revision hiện tại r{selected.currentRevision}</Badge></h2>
          <ProfileEditor workspaceId={workspace.id} hubId={hub.id} profile={selected} rules={selectedRules} canEdit={canEdit} isOwner={isOwner} />
          <div data-testid="revision-history">
            <h3 className="text-sm font-semibold">Lịch sử revision (bất biến)</h3>
            <ol className="mt-1 space-y-1 text-xs text-slate-600 dark:text-slate-300">
              {history?.items.map((r) => <li key={r.revision} data-testid={`revision-${r.revision}`}>r{r.revision} · {r.kind} · {r.createdAt.slice(0, 19).replace("T", " ")} UTC · hash {r.rulesHash.slice(0, 8)}</li>)}
            </ol>
            {history?.hasMore ? <p className="text-xs text-slate-500">Chỉ hiển thị 20 revision gần nhất.</p> : null}
          </div>
        </Card>
      ) : null}

      <Card className="space-y-3 p-4" data-testid="channel-brands">
        <h2 className="text-base font-semibold">Kênh, brand và hồ sơ hiệu lực</h2>
        <p className="text-sm text-slate-600 dark:text-slate-300">Brand được gán rõ ràng cho từng kênh (mỗi kênh tối đa một brand), không suy ra từ nhóm kênh.</p>
        {activeChannels.length === 0 ? <EmptyState title="Chưa có kênh">Thêm kênh ở mục Quản lý kênh để gán brand và xem hồ sơ hiệu lực.</EmptyState> : (
          <ul className="divide-y divide-slate-200 dark:divide-slate-700">
            {activeChannels.map((c) => (
              <li key={c.id} className="flex flex-wrap items-center justify-between gap-2 py-2" data-testid={`channel-row-${c.id}`}>
                <span className="min-w-0 [overflow-wrap:anywhere]"><strong>{c.name}</strong> <Badge>{c.platform}</Badge></span>
                <BrandForm workspaceId={workspace.id} hubId={hub.id} channelId={c.id} current={brands.get(c.id) ?? null} canEdit={canEdit} />
                <Link href={`${base}?channel=${c.id}`} className="text-sm font-medium text-indigo-600 hover:underline" data-testid={`preview-${c.id}`}>Xem hồ sơ hiệu lực</Link>
              </li>
            ))}
          </ul>
        )}
      </Card>

      {preview ? (
        <Card className="space-y-3 p-4" data-testid="effective-preview">
          <h2 className="text-base font-semibold">Hồ sơ hiệu lực</h2>
          <form method="get" className="flex flex-wrap items-center gap-4 text-sm">
            <input type="hidden" name="channel" value={channelParam.success ? channelParam.data : ""} />
            <label className="flex items-center gap-2"><input type="checkbox" name="sensitive" value="1" defaultChecked={sensitive} /> Chủ đề nhạy cảm</label>
            <label className="flex items-center gap-2"><input type="checkbox" name="image" value="1" defaultChecked={hasImage} /> Có ảnh (caption)</label>
            <button type="submit" className="rounded-md bg-slate-100 px-3 py-1.5 text-sm font-medium text-slate-700 hover:bg-slate-200">Cập nhật xem trước</button>
          </form>
          {!preview.ok ? (
            <Notice tone="error" testId="preview-error">{preview.reason === "archived_or_invalid" ? "Một hồ sơ tổ tiên đã lưu trữ hoặc ràng buộc không hợp lệ. Không có hồ sơ hiệu lực (không dùng giá trị dự phòng)." : preview.reason === "not_found" ? "Không tìm thấy kênh đang hoạt động." : "Không thể tính hồ sơ hiệu lực."}</Notice>
          ) : (
            <>
              <p className="text-xs text-slate-500" data-testid="preview-meta">Nền tảng {preview.effective.platform} · brand {preview.brandKey ?? "chưa gán"} · tổ tiên: {preview.layers.map((l) => `${SCOPE_LABEL[l.scope]} r${l.revision}`).join(" → ") || "không có hồ sơ"} · chính sách {preview.policyVersion}</p>
              {preview.effective.editorialDisabledAll ? <Notice tone="warning" testId="preview-all-disabled">Owner đã tắt tất cả quy tắc biên tập của HUB; chỉ quy tắc hệ thống áp dụng.</Notice> : null}
              <div className="overflow-x-auto"><table className="w-full text-left text-sm" data-testid="preview-table">
                <thead><tr><th className="py-1 pr-3">Quy tắc biên tập</th><th className="pr-3">Trạng thái</th><th className="pr-3">Giá trị</th><th>Nguồn</th></tr></thead>
                <tbody>{preview.effective.fields.map((f) => (
                  <tr key={f.field} data-testid={`preview-${f.field}`} className="border-t border-slate-200 dark:border-slate-700 align-top">
                    <td className="py-1 pr-3">{FIELD_LABELS[f.field]}</td><td className="pr-3">{STATUS_TEXT[f.status]}</td><td className="pr-3 [overflow-wrap:anywhere]">{show(f.value)}</td>
                    <td className="text-xs text-slate-500">{f.from ? SCOPE_LABEL[f.from] : "—"}{f.blocked.length ? ` · bỏ qua ${f.blocked.map((b) => `${SCOPE_LABEL[b.scope]} (${b.reason === "mandatory_above" ? "bị rule bắt buộc chặn" : "bị rule tắt chặn"})`).join(", ")}` : ""}{f.systemAdjustments.length ? ` · hệ thống: ${f.systemAdjustments.join(", ")}` : ""}</td>
                  </tr>))}</tbody>
              </table></div>
              {preview.effective.systemConstraints.emoji === "none" ? <p className="text-xs font-medium text-slate-700 dark:text-slate-200" data-testid="preview-system-emoji"><Lock size={12} className="mr-1 inline" aria-hidden />Ràng buộc hệ thống hiệu lực: không dùng emoji (chủ đề nhạy cảm) — áp dụng kể cả khi Owner tắt tất cả quy tắc biên tập.</p> : null}
              <p className="text-xs text-slate-600 dark:text-slate-300" data-testid="preview-technical"><Lock size={12} className="mr-1 inline" aria-hidden />Giới hạn kỹ thuật cứng: {preview.effective.technical.hardLimit} ({preview.effective.technical.limitKind}, đơn vị adapter UTF-16); độ dài mục tiêu chỉ là mục tiêu biên tập.</p>
              <ul className="text-xs text-amber-800 dark:text-amber-300" data-testid="preview-warnings">{preview.effective.warnings.map((w) => <li key={w}>Cảnh báo: {w}</li>)}</ul>
            </>
          )}
        </Card>
      ) : null}
      <Link href={`/w/${workspace.id}/hubs/${hub.id}/channels`} className="text-sm font-medium text-indigo-600 hover:underline">Quản lý kênh của HUB</Link>
    </div>
  );
}
