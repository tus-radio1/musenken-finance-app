/**
 * Subsidy rows of the ledger (Issue #90, PR4).
 *
 * Legacy items (`ledger_mode` other than "linked") still produce virtual
 * ledger rows. Linked items produce none: their purchases and grants are real
 * transactions, annotated with a per-transaction link summary instead.
 * Spec: .claude/docs/plans/subsidy-pr4-spec.md section 5.
 */

import { getSortableDateValue } from "@/lib/date";
import { SUBSIDY_STATUS_DISPLAY, getStatusDisplay } from "@/lib/status-display";
import type {
  SubsidyItemData,
  TransactionRow,
  TransactionSubsidyLink,
} from "@/lib/ledger";

/** Legacy item statuses that produce virtual ledger rows. */
export const LEGACY_LEDGER_SUBSIDY_STATUSES = [
  "approved",
  "receipt_received",
  "receipt_submitted",
  "paid",
  "unexecuted",
] as const;

export const UNEXECUTED_SUBSIDY_STATUS = "unexecuted";

/** Labels of the legacy 未執行 virtual expense row (spec 5.4, option A). */
export const UNEXECUTED_ROW_DESCRIPTION_PREFIX = "[未執行]";
export const UNEXECUTED_ROW_REMARKS =
  "支援金の対象外（未執行）。購入額を班の支出として計上";
export const UNEXECUTED_SUBSIDY_BADGE_LABEL = "支援金対象外（未執行）";

/**
 * Item statuses after which no subsidy will be paid. A purchase linked only to
 * such items stays an ordinary club-fee expense and is badged as excluded
 * (issue #215); the links themselves are kept as history.
 */
export const SUBSIDY_EXCLUDED_ITEM_STATUSES = [
  UNEXECUTED_SUBSIDY_STATUS,
  "rejected",
  "application_rejected",
] as const;

type ExcludedItemStatus = (typeof SUBSIDY_EXCLUDED_ITEM_STATUSES)[number];

function isExcludedItemStatus(status: string | null | undefined): status is ExcludedItemStatus {
  return (SUBSIDY_EXCLUDED_ITEM_STATUSES as readonly (string | null | undefined)[]).includes(status);
}

/**
 * Badge label of a purchase whose linked items are all excluded: the shared
 * status in parentheses, or the plain label when the statuses differ. Status
 * labels come from the registry so the wording cannot drift.
 */
export function excludedPurchaseBadgeLabel(
  items: readonly { status?: string | null }[],
): string | null {
  if (items.length === 0 || !items.every((item) => isExcludedItemStatus(item.status))) return null;
  const statuses = new Set(items.map((item) => item.status as ExcludedItemStatus));
  if (statuses.size !== 1) return "支援金対象外";
  const [status] = [...statuses];
  return status === UNEXECUTED_SUBSIDY_STATUS
    ? UNEXECUTED_SUBSIDY_BADGE_LABEL
    : `支援金対象外（${SUBSIDY_STATUS_DISPLAY[status].label}）`;
}

type LegacyLedgerStatus = (typeof LEGACY_LEDGER_SUBSIDY_STATUSES)[number];

function isLegacyLedgerItem(item: SubsidyItemData): boolean {
  return (
    item.ledger_mode !== "linked" &&
    LEGACY_LEDGER_SUBSIDY_STATUSES.includes(item.status as LegacyLedgerStatus)
  );
}

function toAmount(value: number | null | undefined): number {
  return Number(value) || 0;
}

/**
 * A legacy item's FK transactions are hidden only when its virtual rows
 * replace them: always for the four executed statuses, and for 未執行 only
 * when the virtual expense row exists.
 */
function hidesLegacyFkTransactions(item: SubsidyItemData): boolean {
  return (
    item.status !== UNEXECUTED_SUBSIDY_STATUS || toAmount(item.actual_amount) > 0
  );
}

function buildExpenseRow(
  item: SubsidyItemData,
  groupId: string | null,
  receiptUrl: string | null,
): TransactionRow {
  const isUnexecuted = item.status === UNEXECUTED_SUBSIDY_STATUS;
  return {
    id: `subsidy-expense-${item.id}`,
    date: item.created_at,
    amount: -toAmount(item.actual_amount),
    description: isUnexecuted
      ? `${UNEXECUTED_ROW_DESCRIPTION_PREFIX} ${item.name}`
      : `[支援金支出] ${item.name}`,
    accounting_group_id: groupId,
    approval_status: "refunded",
    receipt_url: receiptUrl,
    created_by: item.applicant_id,
    approved_by: null,
    rejected_reason: null,
    remarks: isUnexecuted ? UNEXECUTED_ROW_REMARKS : "支援金対象の支出",
    is_subsidy: true,
    subsidy_id: item.id,
    ...(isUnexecuted ? { subsidy_status: UNEXECUTED_SUBSIDY_STATUS } : {}),
  };
}

function buildIncomeRow(
  item: SubsidyItemData,
  groupId: string | null,
  receiptUrl: string | null,
): TransactionRow {
  return {
    id: `subsidy-income-${item.id}`,
    date: item.receipt_date || item.created_at,
    amount: toAmount(item.approved_amount),
    description: `[支援金収入] ${item.name}`,
    accounting_group_id: groupId,
    approval_status: item.status === "paid" ? "refunded" : "approved",
    receipt_url: receiptUrl,
    created_by: item.applicant_id,
    approved_by: null,
    rejected_reason: null,
    remarks:
      item.status === "paid"
        ? "支援金として受領済"
        : `支援金として${getStatusDisplay("subsidy", "approved").label}（未受領）`,
    is_subsidy: true,
    subsidy_id: item.id,
  };
}

/**
 * Combine real transactions with the virtual rows of legacy subsidy items.
 * FK transactions replaced by a virtual row are dropped so that each
 * purchase is counted once. Linked items never produce virtual rows.
 */
export function synthesizeLedgerRows(
  txRows: TransactionRow[],
  subsidyData: SubsidyItemData[],
  requestedGroupId?: string | null,
): TransactionRow[] {
  const legacyItems = subsidyData.filter(isLegacyLedgerItem);
  const hiddenFkIds = new Set(
    legacyItems.filter(hidesLegacyFkTransactions).map((item) => item.id),
  );

  const filteredTxRows = txRows.filter(
    (tx) => !tx.subsidy_item_id || !hiddenFkIds.has(tx.subsidy_item_id),
  );

  const subsidyRows: TransactionRow[] = [];
  for (const item of legacyItems) {
    const relatedTx = txRows.find((tx) => tx.subsidy_item_id === item.id);
    const receiptUrl = relatedTx ? relatedTx.receipt_url : null;
    const groupId =
      requestedGroupId ||
      relatedTx?.accounting_group_id ||
      item.accounting_group_id ||
      null;

    if (toAmount(item.actual_amount) > 0) {
      subsidyRows.push(buildExpenseRow(item, groupId, receiptUrl));
    }
    if (
      item.status !== UNEXECUTED_SUBSIDY_STATUS &&
      toAmount(item.approved_amount) > 0
    ) {
      subsidyRows.push(buildIncomeRow(item, groupId, receiptUrl));
    }
  }

  const combinedRows = [...filteredTxRows, ...subsidyRows];
  combinedRows.sort(
    (a, b) => getSortableDateValue(b.date) - getSortableDateValue(a.date),
  );
  return combinedRows;
}

/** One row of the `subsidy_item_links` read used by the ledger. */
export type SubsidyItemLinkRecord = {
  id?: string;
  transaction_id: string;
  role: string;
  subsidy_item_id: string;
  /** Null when the caller cannot read the item through RLS. */
  allocated_amount?: number | null;
  actual_quantity?: number | null;
  actual_unit_price?: number | null;
  purchase_note?: string | null;
  subsidy_items: { name: string | null; status: string | null; version?: number; requested_amount?: number } | null;
};

export type ConfirmedPurchaseAllocationRecord = {
  subsidy_item_id: string;
  allocated_amount: number | string;
  approval_status: string | null;
  approved_by: string | null;
  approved_at: string | null;
};

/** Match private.subsidy_purchase_is_confirmed() in the PR5 RPC. */
export function isConfirmedPurchaseAllocation(record: Pick<ConfirmedPurchaseAllocationRecord,
  "approval_status" | "approved_by" | "approved_at">): boolean {
  if (record.approval_status === "approved" || record.approval_status === "refunded") return true;
  return (record.approval_status === "accepted" || record.approval_status === "receipt_received")
    && record.approved_by !== null && record.approved_at !== null;
}

/** Sum confirmed purchase allocations by item, keeping yen totals exact. */
export function summarizeConfirmedPurchaseAllocations(
  records: readonly ConfirmedPurchaseAllocationRecord[],
  itemIds: readonly string[] = [],
): Map<string, string> {
  const totals = new Map<string, bigint>(itemIds.map((id) => [id, BigInt(0)]));
  for (const record of records) {
    if (!isConfirmedPurchaseAllocation(record)) continue;
    totals.set(record.subsidy_item_id,
      (totals.get(record.subsidy_item_id) ?? BigInt(0)) + BigInt(record.allocated_amount));
  }
  return new Map([...totals].map(([id, total]) => [id, total.toString()]));
}

function compareLinkItems(
  a: TransactionSubsidyLink["items"][number],
  b: TransactionSubsidyLink["items"][number],
): number {
  if (a.name === null && b.name !== null) return 1;
  if (a.name !== null && b.name === null) return -1;
  const byName = (a.name ?? "").localeCompare(b.name ?? "", "ja");
  return byName !== 0 ? byName : a.id.localeCompare(b.id);
}

/**
 * Summarize link rows into one entry per transaction. Items are
 * de-duplicated by id and ordered by name (hidden items last). A transaction
 * counts as a purchase only when every link is a purchase link; anything
 * else is treated as a grant, whose income is counted only once received.
 */
export function summarizeTransactionSubsidyLinks(
  links: readonly SubsidyItemLinkRecord[],
): Map<string, TransactionSubsidyLink> {
  const grouped = new Map<
    string,
    { role: TransactionSubsidyLink["role"]; items: Map<string, TransactionSubsidyLink["items"][number]> }
  >();

  for (const link of links) {
    const entry = grouped.get(link.transaction_id) ?? {
      role: "purchase" as const,
      items: new Map(),
    };
    const role: TransactionSubsidyLink["role"] =
      entry.role === "grant" || link.role !== "purchase" ? "grant" : "purchase";
    const items = new Map(entry.items);
    if (!items.has(link.subsidy_item_id)) {
      items.set(link.subsidy_item_id, {
        id: link.subsidy_item_id,
        name: link.subsidy_items?.name ?? null,
        status: link.subsidy_items?.status ?? null,
        ...(link.subsidy_items?.version !== undefined ? { version: link.subsidy_items.version } : {}),
        ...(link.subsidy_items?.requested_amount !== undefined ? { requested_amount: link.subsidy_items.requested_amount } : {}),
        ...(link.allocated_amount != null ? { allocated_amount: link.allocated_amount } : {}),
        ...(link.actual_quantity != null ? { actual_quantity: link.actual_quantity } : {}),
        ...(link.actual_unit_price != null ? { actual_unit_price: link.actual_unit_price } : {}),
        ...(link.purchase_note != null ? { purchase_note: link.purchase_note } : {}),
      });
    }
    grouped.set(link.transaction_id, { role, items });
  }

  return new Map(
    [...grouped].map(([transactionId, entry]) => [
      transactionId,
      { role: entry.role, items: [...entry.items.values()].sort(compareLinkItems) },
    ]),
  );
}
