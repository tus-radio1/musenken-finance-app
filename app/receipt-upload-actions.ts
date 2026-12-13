"use server";

import { createAdminClient } from "@/utils/supabase/server";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { isTier7 } from "@/lib/roles/permissions";
import { uploadRateLimiter } from "@/lib/rate-limit";
import { removeUnreferencedReceipt } from "@/lib/receipt-storage";
import {
  ALLOWED_RECEIPT_MIME_TYPES,
  MAX_RECEIPT_FILE_SIZE_BYTES,
  RECEIPT_MIME_EXTENSIONS,
  isAllowedReceiptMimeType,
  isReceiptPathOwnedBy,
} from "@/lib/receipt-upload";
import { reportError } from "@/lib/report-error";

function isNotFoundError(error: unknown): boolean {
  if (typeof error !== "object" || error === null) return false;
  const { status, statusCode } = error as { status?: unknown; statusCode?: unknown };
  return status === 404 || statusCode === "404";
}

type ReceiptMimeType = keyof typeof RECEIPT_MIME_EXTENSIONS;

type UploadDescriptor = {
  size: number;
  mimeType: string;
};

const RECEIPT_UPLOAD_ERROR = "アップロードに失敗しました";
const RECEIPT_VERIFY_ERROR = "アップロードした書類を確認できませんでした";
const RECEIPT_METADATA_ERROR = "書類の形式またはサイズが正しくありません";
const RECEIPT_PATH_ERROR = "領収書URLの形式が不正です";

function isUploadDescriptor(value: unknown): value is UploadDescriptor {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const descriptor = value as Record<string, unknown>;
  return Object.keys(descriptor).length === 2
    && Object.hasOwn(descriptor, "size")
    && Object.hasOwn(descriptor, "mimeType")
    && typeof descriptor.size === "number"
    && Number.isSafeInteger(descriptor.size)
    && descriptor.size > 0
    && descriptor.size <= MAX_RECEIPT_FILE_SIZE_BYTES
    && typeof descriptor.mimeType === "string"
    && isAllowedReceiptMimeType(descriptor.mimeType);
}

function isOwnedReceiptUploadPath(path: string, userId: string): boolean {
  if (!isReceiptPathOwnedBy(path, userId)) return false;
  const extensions = Object.values(RECEIPT_MIME_EXTENSIONS).join("|");
  const escapedUserId = userId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return new RegExp(
    `^${escapedUserId}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.(?:${extensions})$`,
  ).test(path);
}

function mimeTypeForPath(path: string): ReceiptMimeType | null {
  const extension = path.split(".").at(-1);
  return ALLOWED_RECEIPT_MIME_TYPES.find(
    (mimeType) => RECEIPT_MIME_EXTENSIONS[mimeType] === extension,
  ) ?? null;
}

function uploadLimitMessage(resetAt: number): string {
  const retryMinutes = Math.ceil((resetAt - Date.now()) / 1000 / 60);
  return `アップロード回数の上限に達しました。${retryMinutes}分後に再試行してください。`;
}

/** Issue a capability to upload once to a server-generated, non-overwriting path; it remains valid for about two hours. */
export async function createReceiptUploadUrlAction(input: unknown) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の作成権限がありません" };
  if (!isUploadDescriptor(input)) {
    return { error: "ファイルの形式またはサイズが正しくありません" };
  }

  const rateLimitResult = await uploadRateLimiter.check(authResult.context.userId);
  if (!rateLimitResult.success) return { error: uploadLimitMessage(rateLimitResult.resetAt) };

  const mimeType = input.mimeType as ReceiptMimeType;
  const extension = RECEIPT_MIME_EXTENSIONS[mimeType];
  const filePath = `${authResult.context.userId}/${crypto.randomUUID()}.${extension}`;

  try {
    const { data, error } = await createAdminClient()
      .storage.from("receipts")
      .createSignedUploadUrl(filePath, { upsert: false });
    if (error || !data?.token) {
      reportError(error ?? new Error("Signed upload URL has no token"), "createReceiptUploadUrl");
      return { error: RECEIPT_UPLOAD_ERROR };
    }
    return { success: true as const, filePath, token: data.token };
  } catch (error) {
    reportError(error, "createReceiptUploadUrl");
    return { error: RECEIPT_UPLOAD_ERROR };
  }
}

/** Verify a completed upload's Storage metadata before exposing its path. */
export async function completeReceiptUploadAction(input: unknown) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の変更権限がありません" };

  if (!input || typeof input !== "object" || Array.isArray(input)) {
    return { error: RECEIPT_PATH_ERROR };
  }
  const value = input as Record<string, unknown>;
  if (Object.keys(value).length !== 1 || typeof value.filePath !== "string") {
    return { error: RECEIPT_PATH_ERROR };
  }
  const filePath = value.filePath;
  if (!isOwnedReceiptUploadPath(filePath, authResult.context.userId)) {
    return { error: RECEIPT_PATH_ERROR };
  }

  const expectedMimeType = mimeTypeForPath(filePath);
  if (!expectedMimeType) return { error: RECEIPT_PATH_ERROR };

  try {
    const admin = createAdminClient();
    const { data, error } = await admin.storage.from("receipts").info(filePath);
    if (error || !data) {
      // A missing object (404) means the upload did not happen: a user condition.
      if (error && !isNotFoundError(error)) reportError(error, "completeReceiptUpload");
      return { error: RECEIPT_VERIFY_ERROR };
    }

    const { size, contentType } = data;
    const metadataMatches = typeof size === "number"
      && Number.isSafeInteger(size)
      && size > 0
      && size <= MAX_RECEIPT_FILE_SIZE_BYTES
      && typeof contentType === "string"
      && isAllowedReceiptMimeType(contentType)
      && contentType === expectedMimeType;

    if (!metadataMatches) {
      try {
        await removeUnreferencedReceipt(filePath, authResult.context.userId);
      } catch {
        // The verification failure is returned even if best-effort cleanup fails.
      }
      return { error: RECEIPT_METADATA_ERROR };
    }

    return { success: true as const, filePath };
  } catch (error) {
    reportError(error, "completeReceiptUpload");
    return { error: RECEIPT_VERIFY_ERROR };
  }
}
