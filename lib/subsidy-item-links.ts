/**
 * Messages and checks for subsidy items that purchases are linked to
 * (issue #215). Pure, so server actions, UI and tests share one wording.
 */

/** Applicant-facing form of `subsidy_item_linked_content_locked` (the group is the only locked field they can edit). */
export const APPLICANT_ITEM_GROUP_LOCKED_MESSAGE = "購入が紐付いている申請の会計グループは変更できません";

/** Deleting an own 受付中 item that purchases are linked to (FK RESTRICT on subsidy_item_links). */
export const ITEM_DELETE_BLOCKED_BY_LINKS_MESSAGE =
  "経費申請が紐付いているため削除できません。経費申請の内訳から外すか、経費申請を取り下げてください";

/** FK 23503 raised when a hard delete hits `subsidy_item_links.subsidy_item_id`. */
export function isItemLinksForeignKeyViolation(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;
  const { code, message } = error as { code?: unknown; message?: unknown };
  return code === "23503" && typeof message === "string" && message.includes("subsidy_item_links");
}
