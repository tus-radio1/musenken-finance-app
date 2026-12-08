import type { TransactionSubsidyLink } from "@/lib/ledger";
import {
  linkAllocations,
  type EligiblePurchaseItem,
  type ExpectedPurchaseItem,
  type PurchaseAllocation,
} from "@/lib/subsidy-purchase";

/**
 * Form rules of the admin correction dialog for refunded linked purchases
 * (PR6). Kept free of React so the add-item flow, the expected-item set and
 * the preview key can be unit-tested; the dialog owns only the state.
 */

export type CorrectionRow = { itemId: string; name: string; amount: string; base: PurchaseAllocation | null };

const MAX_YEN = 2_147_483_647;
const UNREADABLE_ITEM_NAME = "閲覧できない項目";

export function parseCorrectionYen(value: string): number | null {
  if (value.trim() === "") return null;
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed >= 1 && parsed <= MAX_YEN ? parsed : null;
}

export function initialCorrectionRows(link: TransactionSubsidyLink): CorrectionRow[] {
  const allocations = linkAllocations(link);
  return link.items.map((item, index) => ({
    itemId: item.id,
    name: item.name ?? UNREADABLE_ITEM_NAME,
    amount: String(allocations[index]?.allocated_amount ?? ""),
    base: allocations[index] ?? null,
  }));
}

/** Adds a candidate item as a new row with an empty amount; unknown or duplicate items are ignored. */
export function addCorrectionRow(rows: CorrectionRow[], candidates: EligiblePurchaseItem[], itemId: string): CorrectionRow[] {
  if (rows.some((row) => row.itemId === itemId)) return rows;
  const item = candidates.find((candidate) => candidate.id === itemId);
  if (!item) return rows;
  return [...rows, { itemId: item.id, name: item.name, amount: "", base: null }];
}

/** Kept rows keep their recorded details; only the amount may change. */
export function buildCorrectionAllocations(rows: CorrectionRow[]): PurchaseAllocation[] | null {
  const result: PurchaseAllocation[] = [];
  for (const row of rows) {
    const amount = parseCorrectionYen(row.amount);
    if (amount === null) return null;
    result.push(row.base ? { ...row.base, allocated_amount: amount } : { subsidy_item_id: row.itemId, allocated_amount: amount });
  }
  return result;
}

/**
 * The RPC expects the exact union of current and proposed items with their
 * authoritative status and version: current items come from the link,
 * added items from the server-provided candidates. A missing version, or an
 * added item that is not a candidate, makes the request impossible (null).
 */
export function buildCorrectionExpected(
  link: TransactionSubsidyLink,
  rows: CorrectionRow[],
  candidates: EligiblePurchaseItem[],
): ExpectedPurchaseItem[] | null {
  const expected = new Map<string, ExpectedPurchaseItem>();
  for (const item of link.items) {
    if (item.version === undefined || !item.status) return null;
    expected.set(item.id, { id: item.id, status: item.status as ExpectedPurchaseItem["status"], version: item.version });
  }
  for (const row of rows) {
    if (expected.has(row.itemId)) continue;
    const candidate = candidates.find((item) => item.id === row.itemId);
    if (!candidate) return null;
    expected.set(candidate.id, { id: candidate.id, status: candidate.status, version: candidate.version });
  }
  return [...expected.values()];
}

/** A preview is valid only for the exact inputs it was made for. */
export function correctionInputKey(input: {
  allocations: PurchaseAllocation[] | null;
  expected: ExpectedPurchaseItem[] | null;
  reason: string;
  version: number;
}): string {
  return JSON.stringify({ allocations: input.allocations, expected: input.expected, reason: input.reason.trim(), version: input.version });
}

export const CORRECTION_CONFLICT_KEYS: readonly string[] = ["subsidy_purchase_conflict", "subsidy_status_conflict"];

export type CorrectionFailureAction = "refresh" | "uncertain" | "show";

/**
 * Conflicts close the dialog and refresh; an execution whose outcome is
 * unknown blocks further attempts until the page is reloaded; anything else
 * is shown in the dialog.
 */
export function classifyCorrectionFailure(failure: { errorKey?: string; uncertain?: boolean }): CorrectionFailureAction {
  if (CORRECTION_CONFLICT_KEYS.includes(failure.errorKey ?? "")) return "refresh";
  if (failure.uncertain === true) return "uncertain";
  return "show";
}
