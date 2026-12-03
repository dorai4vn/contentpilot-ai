"use server";

import { revalidatePath } from "next/cache";
import { cookies } from "next/headers";
import { redirect } from "next/navigation";

import { requireUser } from "@/lib/auth/dal";
import { workspaceNameSchema } from "@/lib/validation/auth";
import { uuidSchema } from "@/lib/validation/content";
import { DEFAULT_WORKSPACE_COOKIE, workspaceHomePath } from "@/lib/workspaces/entry";
import { createWorkspace, getMyWorkspace } from "@/lib/workspaces/queries";

export type CreateWorkspaceState = { error?: string; ok?: boolean };

export async function createWorkspaceAction(
  _prev: CreateWorkspaceState,
  formData: FormData,
): Promise<CreateWorkspaceState> {
  // Server Actions are public endpoints: always re-verify the session here.
  await requireUser();

  const parsed = workspaceNameSchema.safeParse(formData.get("name") ?? "");
  if (!parsed.success) {
    return { error: parsed.error.issues[0]?.message ?? "Tên không hợp lệ." };
  }

  try {
    await createWorkspace(parsed.data);
  } catch {
    return { error: "Không thể tạo không gian làm việc. Vui lòng thử lại." };
  }

  revalidatePath("/dashboard");
  return { ok: true };
}

/**
 * Remembers the chosen workspace as the entry default. The server verifies membership first (RLS) and stores only
 * the id in an httpOnly cookie; the id is verified again on every entry, so the cookie grants nothing by itself.
 */
export async function rememberWorkspaceAction(formData: FormData): Promise<void> {
  const user = await requireUser();
  const id = uuidSchema.safeParse(formData.get("workspaceId"));
  if (!id.success) redirect("/dashboard?all=1");
  const workspace = await getMyWorkspace(user, id.data);
  if (!workspace) redirect("/dashboard?all=1");
  (await cookies()).set(DEFAULT_WORKSPACE_COOKIE, workspace.id, {
    httpOnly: true, sameSite: "lax", secure: process.env.NODE_ENV === "production", path: "/", maxAge: 60 * 60 * 24 * 180,
  });
  redirect(workspaceHomePath(workspace.id));
}
