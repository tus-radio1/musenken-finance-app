/**
 * Japanese messages for the receipt attachment errors raised by the database
 * guard (Issue #183): triggers and SECURITY DEFINER RPCs that attach a receipt
 * path raise these messages when the path is not an attachable upload.
 */
const RECEIPT_ATTACHMENT_ERRORS = {
  receipt_not_owned: "自分でアップロードした書類だけ添付できます",
  receipt_object_missing: "添付する書類が見つかりません。もう一度アップロードしてください",
  receipt_object_invalid: "書類の形式またはサイズが正しくありません",
  receipt_upload_unverified: "書類のアップロードが完了していません。もう一度アップロードしてください",
} as const satisfies Record<string, string>;

/** User-facing Japanese text for a receipt attachment DB error, or null for any other error. */
export function receiptAttachmentErrorMessage(error: unknown): string | null {
  if (!error || typeof error !== "object") return null;
  const { message } = error as { message?: unknown };
  if (typeof message !== "string" || !Object.hasOwn(RECEIPT_ATTACHMENT_ERRORS, message)) return null;
  return RECEIPT_ATTACHMENT_ERRORS[message as keyof typeof RECEIPT_ATTACHMENT_ERRORS];
}
