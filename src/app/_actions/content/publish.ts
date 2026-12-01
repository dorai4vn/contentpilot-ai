"use server";

import { revalidatePath } from "next/cache";
import { after } from "next/server";

import { requireUser } from "@/lib/auth/dal";
import { CONTENT_ERROR_MESSAGES, ContentError, type ContentErrorCode } from "@/lib/content/errors";
import { contentPaths } from "@/lib/content/paths";
import { externalDestinationIds, listImageGates } from "@/lib/content/image-gate";
import { approvalBlockedByGate, imageGateMessage } from "@/lib/content/image-gate-status";
import { dispatchApprovedDeliveries } from "@/lib/sports-news/dispatch";
import {
  approvePublishRequest,
  cancelPublishRequest,
  getPublishRequest,
  type ApprovedPost,
  type PublishRequest,
  rejectPublishRequest,
  requestPostPublish,
} from "@/lib/content/publish-requests";
import {
  approvePublishFormSchema,
  bulkApprovePublishSchema,
  bulkRejectPublishSchema,
  cancelPublishFormSchema,
  rejectPublishFormSchema,
  requestPublishFormSchema,
} from "@/lib/validation/publish-actions";

import { type ActionResult, type ActionState, failure, parseForm, runAction } from "./action-result";

/**
 * Server Actions for M4 human approval of publishing — the HUMAN path only.
 *
 * - Every action re-verifies the session (requireUser) and validates the form with
 *   a strict schema: no user id, role, approved/published state or approver is
 *   accepted from the client.
 * - Writes go through the M4.2 data layer (src/lib/content/publish-requests.ts),
 *   which uses the user's own Supabase session (RLS); the database RPCs decide.
 * - Approval is its own action, triggered only by an explicit form submission
 *   carrying confirm=approve. Nothing here approves as a side effect of reading,
 *   loading a page or sending a request.
 * - The AI agent never reaches these actions: agent code may not import them
 *   (ESLint rule + unit test). The agent path (M4.6) will use the data layer's
 *   request function only and send the agent marker header, which makes the
 *   database refuse approve/reject. The absence of that header is never treated
 *   as proof that a human is acting: human authority comes from the session and
 *   the owner/admin role checked by the database.
 * - CSRF: Next.js Server Actions accept only POST and compare Origin with Host
 *   (no serverActions.allowedOrigins override in next.config.ts).
 */

export type PublishActionData = {
  workspaceId: string;
  postId: string;
  requestId: string;
  requestStatus: PublishRequest["status"];
  /** Post status after approval. External deliveries are queued. */
  postStatus?: ApprovedPost["status"];
  /** New post version after publishing (the post page must reload with it). */
  postVersion?: number;
};

function revalidatePublishPaths(workspaceId: string, postId: string, projectId?: string) {
  revalidatePath(contentPaths.post(workspaceId, postId));
  revalidatePath(contentPaths.approvals(workspaceId));
  revalidatePath(contentPaths.workspace(workspaceId));
  if (projectId) revalidatePath(contentPaths.project(workspaceId, projectId));
}

/**
 * After a committed human approval that queued an external delivery, ask the
 * existing delivery worker to process it now instead of waiting for the cron.
 * Runs after the response; it never approves anything and its failure never
 * affects the approval (the delivery simply stays queued for the scheduled run).
 */
function dispatchQueuedDeliveries(workspaceId: string, posts: ApprovedPost[]) {
  if (!posts.some((post) => post.status !== "published")) return;
  after(() => dispatchApprovedDeliveries(workspaceId));
}

function requestDone(request: PublishRequest): PublishActionData {
  revalidatePublishPaths(request.workspaceId, request.postId);
  return {
    workspaceId: request.workspaceId,
    postId: request.postId,
    requestId: request.id,
    requestStatus: request.status,
  };
}

/**
 * The request must exist, be visible to the user and belong to the workspace of
 * the page the form came from (checked against the stored row, never trusted
 * from the form). Anything else is reported as not_found.
 */
async function requestInWorkspace(requestId: string, workspaceId: string): Promise<PublishRequest> {
  const detail = await getPublishRequest({ requestId });
  if (!detail || detail.request.workspaceId !== workspaceId) throw new ContentError("not_found");
  return detail.request;
}

/**
 * Server-side recheck of the image gate (FN12-R2.1) BEFORE the existing approval RPC: never trusts what the client
 * rendered. Returns the user-facing reason for every request whose approval the gate would refuse (external
 * destination with a blocked/unverifiable image; unknown/read errors fail closed). The database delivery gate stays
 * authoritative and unchanged; this only avoids approving what it would refuse. Reject/cancel never call this.
 */
async function approvalGateBlocks(
  workspaceId: string,
  requests: Pick<PublishRequest, "id" | "postVersion" | "destinationId">[],
): Promise<Map<string, string>> {
  const [gates, external] = await Promise.all([
    listImageGates(
      workspaceId,
      requests.map((r) => ({ requestId: r.id, postVersion: r.postVersion, destinationId: r.destinationId })),
    ),
    externalDestinationIds(workspaceId),
  ]);
  const blocked = new Map<string, string>();
  for (const r of requests) {
    const isExternal = external === null ? true : external.has(r.destinationId);
    const gate = gates.get(r.id) ?? { status: "unknown" as const };
    if (approvalBlockedByGate(gate, isExternal)) {
      blocked.set(r.id, imageGateMessage(gate, isExternal) ?? CONTENT_ERROR_MESSAGES.image_gate_blocked);
    }
  }
  return blocked;
}

/** Fields: workspaceId, postId, expectedVersion, destinationId, reason? */
export async function requestPublishAction(
  _prev: ActionState<PublishActionData>,
  formData: FormData,
): Promise<ActionResult<PublishActionData>> {
  await requireUser();
  const input = parseForm(requestPublishFormSchema, formData);
  if (!input.ok) return input.result;
  const { workspaceId, postId, expectedVersion, reason, destinationId } = input.data;
  // Human request: source "user" (the data-layer default). The workspace option
  // makes the data layer verify the post belongs to this workspace, and the
  // destination must be an active destination of that workspace.
  return runAction(
    () => requestPostPublish({ postId, expectedVersion, reason, destinationId }, { workspaceId }),
    requestDone,
  );
}

/**
 * Explicit approval by an owner/admin, scoped to the destination and version the
 * approver was shown. Fields: workspaceId, requestId, expectedPostVersion,
 * expectedDestinationId, confirm ("approve").
 */
export async function approvePublishAction(
  _prev: ActionState<PublishActionData>,
  formData: FormData,
): Promise<ActionResult<PublishActionData>> {
  await requireUser();
  const input = parseForm(approvePublishFormSchema, formData);
  if (!input.ok) return input.result;
  const { workspaceId, requestId, expectedPostVersion, expectedDestinationId } = input.data;
  const stored = await runAction(() => requestInWorkspace(requestId, workspaceId), (r) => r);
  if (!stored.ok) return stored;
  const reason = (await approvalGateBlocks(workspaceId, [stored.data])).get(requestId);
  if (reason !== undefined) return { ok: false, code: "image_gate_blocked", error: reason };
  return runAction(
    async () => {
      await requestInWorkspace(requestId, workspaceId);
      return approvePublishRequest({ requestId, expectedPostVersion, expectedDestinationId });
    },
    (post: ApprovedPost): PublishActionData => {
      revalidatePublishPaths(post.workspaceId, post.id, post.projectId);
      dispatchQueuedDeliveries(post.workspaceId, [post]);
      return {
        workspaceId: post.workspaceId,
        postId: post.id,
        requestId,
        requestStatus: "approved",
        postStatus: post.status,
        postVersion: post.version,
      };
    },
  );
}

/** Rejection by an owner/admin; the post is not changed. Fields: workspaceId, requestId, note? */
export async function rejectPublishAction(
  _prev: ActionState<PublishActionData>,
  formData: FormData,
): Promise<ActionResult<PublishActionData>> {
  await requireUser();
  const input = parseForm(rejectPublishFormSchema, formData);
  if (!input.ok) return input.result;
  const { workspaceId, requestId, note } = input.data;
  return runAction(async () => {
    await requestInWorkspace(requestId, workspaceId);
    return rejectPublishRequest({ requestId, note });
  }, requestDone);
}

/** Withdrawal by the requester or an owner/admin. Fields: workspaceId, requestId */
export async function cancelPublishAction(
  _prev: ActionState<PublishActionData>,
  formData: FormData,
): Promise<ActionResult<PublishActionData>> {
  await requireUser();
  const input = parseForm(cancelPublishFormSchema, formData);
  if (!input.ok) return input.result;
  const { workspaceId, requestId } = input.data;
  return runAction(async () => {
    await requestInWorkspace(requestId, workspaceId);
    return cancelPublishRequest({ requestId });
  }, requestDone);
}

export type BulkApproveItemResult =
  | {
      requestId: string;
      ok: true;
      postStatus: ApprovedPost["status"];
      postVersion: number;
    }
  | { requestId: string; ok: false; code: ContentErrorCode; error: string };

export type BulkApproveData = {
  workspaceId: string;
  results: BulkApproveItemResult[];
};

/**
 * Bulk approval by an owner/admin (issue #26). There is no new approval or
 * publish path: every item goes through exactly the same checks and the same
 * data-layer call as approvePublishAction (workspace scope, owner/admin role,
 * pending status, exact post version, exact destination, database RPC).
 * Items run sequentially, each is judged individually and its own result is
 * returned; a failing item never hides or rolls back the others. The batch is
 * bounded (BULK_APPROVE_MAX) and request ids must be unique.
 */
export async function bulkApprovePublishAction(
  input: unknown,
): Promise<ActionResult<BulkApproveData>> {
  await requireUser();
  const parsed = bulkApprovePublishSchema.safeParse(input);
  if (!parsed.success) return failure("invalid_input");
  const { workspaceId, items } = parsed.data;

  const results: BulkApproveItemResult[] = [];
  const touched: ApprovedPost[] = [];
  // Recheck the image gate for the whole (bounded) batch from stored requests, not from the client's page.
  const stored = new Map<string, PublishRequest>();
  for (const item of items) {
    const found = await runAction(() => requestInWorkspace(item.requestId, workspaceId), (r) => r);
    if (found.ok) stored.set(item.requestId, found.data);
  }
  const gateBlocked = await approvalGateBlocks(workspaceId, [...stored.values()]);
  for (const item of items) {
    const blockedReason = gateBlocked.get(item.requestId);
    if (blockedReason !== undefined) {
      results.push({ requestId: item.requestId, ok: false, code: "image_gate_blocked", error: blockedReason });
      continue;
    }
    const outcome = await runAction(
      async () => {
        await requestInWorkspace(item.requestId, workspaceId);
        return approvePublishRequest({
          requestId: item.requestId,
          expectedPostVersion: item.expectedPostVersion,
          expectedDestinationId: item.expectedDestinationId,
        });
      },
      (post: ApprovedPost) => post,
    );
    if (outcome.ok) {
      touched.push(outcome.data);
      results.push({
        requestId: item.requestId,
        ok: true,
        postStatus: outcome.data.status,
        postVersion: outcome.data.version,
      });
    } else {
      results.push({
        requestId: item.requestId,
        ok: false,
        code: outcome.code,
        error: outcome.error,
      });
    }
  }
  for (const post of touched)
    revalidatePublishPaths(post.workspaceId, post.id, post.projectId);
  revalidatePath(contentPaths.approvals(workspaceId));
  dispatchQueuedDeliveries(workspaceId, touched);
  return { ok: true, data: { workspaceId, results } };
}

export type BulkRejectItemResult =
  | { requestId: string; ok: true }
  | { requestId: string; ok: false; code: ContentErrorCode; error: string };

export type BulkRejectData = {
  workspaceId: string;
  results: BulkRejectItemResult[];
};

/**
 * Bulk rejection by an owner/admin (FN12-F). Each item goes through the same
 * data-layer call as rejectPublishAction (workspace scope, owner/admin role,
 * pending + not expired, database RPC reject_publish_request) after one extra
 * stale check: the post version the reviewer saw must still be the requested one.
 * Items run sequentially and are judged individually. Rejection changes no post
 * and never calls the delivery dispatcher: nothing is published or sent.
 */
export async function bulkRejectPublishAction(
  input: unknown,
): Promise<ActionResult<BulkRejectData>> {
  await requireUser();
  const parsed = bulkRejectPublishSchema.safeParse(input);
  if (!parsed.success) return failure("invalid_input");
  const { workspaceId, items, note } = parsed.data;

  const results: BulkRejectItemResult[] = [];
  for (const item of items) {
    const outcome = await runAction(
      async () => {
        const request = await requestInWorkspace(item.requestId, workspaceId);
        if (request.postVersion !== item.expectedPostVersion) {
          throw new ContentError("version_conflict");
        }
        return rejectPublishRequest({ requestId: item.requestId, note });
      },
      (request: PublishRequest) => request,
    );
    results.push(
      outcome.ok
        ? { requestId: item.requestId, ok: true }
        : { requestId: item.requestId, ok: false, code: outcome.code, error: outcome.error },
    );
  }
  revalidatePath(contentPaths.approvals(workspaceId));
  revalidatePath(contentPaths.workspace(workspaceId));
  return { ok: true, data: { workspaceId, results } };
}
