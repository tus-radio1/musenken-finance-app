import { SUBSIDY_STATUS_DISPLAY } from "@/lib/status-display";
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
  | "not_yet_approved"
  | "receipt_consult"
  | "locked"
  | "unavailable"
  | "other_group"
  | "group_not_fileable";

export type ExpenseSubsidyClassification =
  | { linkable: true }
  | { linkable: false; reason: ExpenseSubsidyBlockReason; message: string };

export const EXPENSE_SUBSIDY_BLOCK_MESSAGES = {
  legacy: "会計が移行処理を行う品目です",
  // The status label comes from the registry so the wording cannot drift.
  not_yet_approved: `${SUBSIDY_STATUS_DISPLAY.approved.label}後に紐付けできます`,
  receipt_consult: "領収書受領済のため会計に相談してください",
  locked: "支援課へ提出済みのため紐付けできません",
  unavailable: "この状態の品目は紐付けできません",
  other_group: "会計グループが違うため別の経費申請に分けてください",
  group_not_fileable: "この会計グループには経費を申請できません",
} as const satisfies Record<ExpenseSubsidyBlockReason, string>;

/** Statuses before approval: the flow has not reached the point where a purchase can be linked. */
const PRE_APPROVAL_STATUSES: ReadonlySet<string> = new Set([
  "pending",
  "accounting_received",
  "application_in_progress",
]);

function blocked(reason: ExpenseSubsidyBlockReason): ExpenseSubsidyClassification {
  return { linkable: false, reason, message: EXPENSE_SUBSIDY_BLOCK_MESSAGES[reason] };
}

/**
 * Whether an applicant may link this item to the 経費申請 being drafted.
 * Mirrors the item checks of the `record_subsidy_purchase` RPC (approved status,
 * linked ledger mode, not filed, same accounting group); the RPC stays the
 * authority and re-checks everything on submit.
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
  if (PRE_APPROVAL_STATUSES.has(item.status)) return blocked("not_yet_approved");
  if (item.status === "receipt_received") return blocked("receipt_consult");
  if (item.status === "receipt_submitted") return blocked("locked");
  // Rejected, unexecuted and paid items are not read into the checklist; guard anyway.
  if (item.status !== "approved") return blocked("unavailable");
  if (item.filing_locked) return blocked("locked");
  // fileableGroupIds is the form's group options, which also omit inactive groups: stricter than the RPC, deliberately.
  if (fileableGroupIds && !fileableGroupIds.includes(item.accounting_group_id)) return blocked("group_not_fileable");
  if (selectedGroupId && selectedGroupId !== item.accounting_group_id) return blocked("other_group");
  return { linkable: true };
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
