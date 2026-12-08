import type { WorkspaceRole } from "@/types/database";

/** Vietnamese names of workspace roles, shared by every page that shows a role. */
export const ROLE_LABELS: Record<WorkspaceRole, string> = {
  owner: "Chủ sở hữu",
  admin: "Quản trị viên",
  member: "Thành viên",
};

/** Per-HUB access labels (CP04.1): Owner full control; Admin manages channels only of granted HUBs; Member reads granted HUBs. */
export const HUB_ACCESS_LABELS = {
  owner: "Owner (Toàn quyền)",
  admin: "Admin (Quản lý kênh)",
  member: "Member (Chỉ xem)",
} as const;
