import { isPreApprovalSubsidyStatus } from "@/lib/status-display";
import type { EligiblePurchaseItem, PurchaseAllocation } from "@/lib/subsidy-purchase";

/**
 * One of the applicant's own active subsidy items, as shown in the 経費申請
 * checklist. Items that cannot be linked are listed too, so the applicant can
 * see why.
 */
export type ExpenseSubsidyItem = EligiblePurchaseItem & {
  ledger_mode: string;
  filing_locked: boolean;
};

export type ExpenseSubsidyBlockReason =
  | "legacy"
  | "receipt_consult"
  | "locked"
  | "unavailable"
  | "other_group"
  | "group_not_fileable";

export type ExpenseSubsidyNotice = "pre_approval";

export type ExpenseSubsidyClassification =
  | { linkable: true; notice?: ExpenseSubsidyNotice }
  | { linkable: false; reason: ExpenseSubsidyBlockReason; message: string };

export const EXPENSE_SUBSIDY_BLOCK_MESSAGES = {
  legacy: "会計が移行処理を行う品目です",
  receipt_consult: "領収書受領済のため会計に相談してください",
  locked: "支援課へ提出済みのため紐付けできません",
  unavailable: "この状態の品目は紐付けできません",
  other_group: "会計グループが違うため別の経費申請に分けてください",
  group_not_fileable: "この会計グループには経費を申請できません",
} as const satisfies Record<ExpenseSubsidyBlockReason, string>;

/** Non-blocking notices for items that can be linked. */
export const EXPENSE_SUBSIDY_NOTICE_MESSAGES = {
  pre_approval: "審査前の品目です。支援金が出なかった場合、この購入は部費で負担します",
} as const satisfies Record<ExpenseSubsidyNotice, string>;

function blocked(reason: ExpenseSubsidyBlockReason): ExpenseSubsidyClassification {
  return { linkable: false, reason, message: EXPENSE_SUBSIDY_BLOCK_MESSAGES[reason] };
}

/**
 * Whether an applicant may link this item to the 経費申請 being drafted.
 * Mirrors the item checks of the purchase RPCs (a status before 受領, linked
 * ledger mode, not filed, same accounting group); the RPC stays the authority
 * and re-checks everything on submit. Items still before 審査 are linkable with
 * a notice (issue #215): without the subsidy the purchase is a 部費 expense.
 *
 * @param selectedGroupId group chosen in the form; empty/null means none yet.
 * @param fileableGroupIds groups the applicant can file into; omit to skip that check.
 */
export function classifyExpenseSubsidyItem(
  item: Pick<ExpenseSubsidyItem, "status" | "ledger_mode" | "filing_locked" | "accounting_group_id">,
  selectedGroupId: string | null | undefined,
  fileableGroupIds?: readonly string[],
): ExpenseSubsidyClassification {
  // Legacy items are converted by 会計; a real expense linked by an applicant would be double-counted.
  if (item.ledger_mode !== "linked") return blocked("legacy");
  if (item.status === "receipt_received") return blocked("receipt_consult");
  if (item.status === "receipt_submitted") return blocked("locked");
  // Rejected, unexecuted and paid items are not read into the checklist; guard anyway.
  const preApproval = isPreApprovalSubsidyStatus(item.status);
  if (item.status !== "approved" && !preApproval) return blocked("unavailable");
  if (item.filing_locked) return blocked("locked");
  // fileableGroupIds is the form's group options, which also omit inactive groups: stricter than the RPC, deliberately.
  if (fileableGroupIds && !fileableGroupIds.includes(item.accounting_group_id)) return blocked("group_not_fileable");
  if (selectedGroupId && selectedGroupId !== item.accounting_group_id) return blocked("other_group");
  return preApproval ? { linkable: true, notice: "pre_approval" } : { linkable: true };
}

/**
 * The checklist replaces the generic 内訳 section only on a new expense with no
 * preset, while the flag is on and the user has at least one active item (the
 * server returns none for Tier 7 and for the flag off). Income hides it too.
 */
export function shouldShowSubsidyChecklist(state: {
  isNew: boolean; hasPreset: boolean; enabled: boolean; itemCount: number; isExpense?: boolean;
}): boolean {
  return state.isNew && !state.hasPreset && state.enabled && state.itemCount > 0 && (state.isExpense ?? true);
}

/** Checking adds a row with a blank (0) amount — the actual price is never guessed; unchecking removes it. */
export function toggleExpenseSubsidyAllocation(
  allocations: readonly PurchaseAllocation[],
  itemId: string,
  checked: boolean,
): PurchaseAllocation[] {
  const without = allocations.filter((a) => a.subsidy_item_id !== itemId);
  return checked ? [...without, { subsidy_item_id: itemId, allocated_amount: 0 }] : without;
}

/** The message shown instead of the row action while the expense has no receipt (the RPC needs one). */
export const LINK_OWN_EXPENSE_RECEIPT_REQUIRED_MESSAGE = "領収書を添付してから紐付けてください";

/**
 * Payload for `linkExistingSubsidyPurchase` when the applicant links their own
 * pending 経費申請 afterwards. The expected item versions come from the list the
 * dialog was opened with, so a stale item is refused by the RPC. Returns null
 * while nothing is checked or a checked item is not in the list.
 */
export function buildLinkOwnExpenseInput(
  transaction: { id: string; version?: number },
  items: readonly Pick<ExpenseSubsidyItem, "id" | "status" | "version">[],
  allocations: readonly PurchaseAllocation[],
): {
  transaction_id: string;
  expected_tx_version: number;
  allocations: PurchaseAllocation[];
  expected_items: { id: string; status: ExpenseSubsidyItem["status"]; version: number }[];
} | null {
  if (!transaction.version || allocations.length === 0) return null;
  const expected = allocations.map((a) => items.find((item) => item.id === a.subsidy_item_id));
  if (expected.some((item) => !item)) return null;
  return {
    transaction_id: transaction.id,
    expected_tx_version: transaction.version,
    allocations: [...allocations],
    expected_items: expected.flatMap((item) => item ? [{ id: item.id, status: item.status, version: item.version }] : []),
  };
}
