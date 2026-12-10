/**
 * 却下理由（transactions.rejected_reason）の検証。
 *
 * 取引が「却下」になるときは理由が必須。承認ボタンのダイアログ・編集フォーム・
 * Server Action が同じ規則を共有するため、純粋関数として切り出している。
 */

/** 却下理由の最大文字数（前後の空白を除いた長さ）。 */
export const REJECTED_REASON_MAX_LENGTH = 500;

export const REJECTED_REASON_REQUIRED_ERROR = "却下理由を入力してください";
export const REJECTED_REASON_TOO_LONG_ERROR = `却下理由は${REJECTED_REASON_MAX_LENGTH}文字以内で入力してください`;

export type RejectedReasonResult =
  | { ok: true; reason: string }
  | { ok: false; error: string };

/**
 * A reason is required only when a row moves INTO rejected. Saving other edits
 * of an already rejected row (including legacy rows with no reason) does not
 * need one.
 */
export function isRejectionTransition(
  previousStatus: string | null | undefined,
  nextStatus: string | null | undefined,
): boolean {
  return nextStatus === "rejected" && previousStatus !== "rejected";
}

/** Trim the reason and check that it is present and within the length limit. */
export function parseRejectedReason(
  input: string | null | undefined,
): RejectedReasonResult {
  const reason = (input ?? "").trim();
  if (reason.length === 0) {
    return { ok: false, error: REJECTED_REASON_REQUIRED_ERROR };
  }
  if (reason.length > REJECTED_REASON_MAX_LENGTH) {
    return { ok: false, error: REJECTED_REASON_TOO_LONG_ERROR };
  }
  return { ok: true, reason };
}
