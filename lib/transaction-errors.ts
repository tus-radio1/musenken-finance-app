/**
 * Error messages shared by the transaction Server Actions and the client
 * components that react to them. "use server" files can only export async
 * functions, so the strings live here.
 */

export const NOT_PENDING_ERROR = "受付中の申請のみ承認・却下できます";

export const STALE_TRANSACTION_ERROR =
  "他の操作で内容が変更されたため更新できませんでした。再読み込みしてください";

/**
 * Whether a failed approve/reject means the row changed under the viewer
 * (decided or edited elsewhere), so the lists showing it should reload.
 */
export function isStaleDecisionError(message: string | undefined): boolean {
  return message === STALE_TRANSACTION_ERROR || message === NOT_PENDING_ERROR;
}
