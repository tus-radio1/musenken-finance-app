/**
 * Pure helpers for the home-screen approval queue (Issue #85).
 *
 * The queue lists pending expense requests across every group for 管理者 and
 * 会計. This module holds the row type, the per-row mode and the sort logic so
 * they can be tested without Supabase.
 */

import {
  getTransactionRowPermissions,
  type TransactionRef,
} from "@/lib/roles/permissions";
import type { RoleAccessContext } from "@/lib/roles/types";

/** Maximum rows loaded into the queue; the rest are reached from the ledger. */
export const QUEUE_LIMIT = 200;

/**
 * How a queue row is handled:
 * - `inline`: approve / reject buttons on the row.
 * - `ledger`: subsidy-linked; the decision needs the ledger dialog.
 * - `none`: the viewer cannot decide this row.
 */
export type QueueRowMode = "inline" | "ledger" | "none";

export type QueueRow = {
  id: string;
  /** Transaction date (YYYY-MM-DD). */
  date: string;
  /** Submission timestamp (`created_at`). */
  createdAt: string;
  /** Signed amount as stored (expenses are negative). */
  amount: number;
  description: string;
  groupId: string;
  groupName: string;
  fiscalYear: number;
  creatorId: string | null;
  creatorName: string;
  financialAccountId: string | null;
  mode: QueueRowMode;
};

export type QueueSortKey = "group" | "applicant" | "amount" | "createdAt";
export type QueueSortDir = "asc" | "desc";

export const DEFAULT_QUEUE_SORT: { key: QueueSortKey; dir: QueueSortDir } = {
  key: "createdAt",
  dir: "asc",
};

export type QueueRowModeInput = {
  createdBy: string | null;
  groupType: string | null;
  isSubsidyLinked: boolean;
  fiscalYear: number;
};

/** Decides how a pending row is handled for the viewer. */
export function getQueueRowMode(
  access: RoleAccessContext,
  row: QueueRowModeInput,
  context: { actorId: string; currentFiscalYear: number | undefined },
): QueueRowMode {
  if (row.isSubsidyLinked) return "ledger";
  const ref: TransactionRef = {
    created_by: row.createdBy,
    approval_status: "pending",
    accounting_group_type: row.groupType,
    transaction_kind: "expense",
    subsidy_link: null,
  };
  const { canApprove } = getTransactionRowPermissions(access, ref, {
    actorId: context.actorId,
    isCurrentFiscalYear: row.fiscalYear === context.currentFiscalYear,
    isReadOnly: false,
  });
  return canApprove ? "inline" : "none";
}

const collator = new Intl.Collator("ja");

function compareByKey(a: QueueRow, b: QueueRow, key: QueueSortKey): number {
  switch (key) {
    case "group":
      return collator.compare(a.groupName, b.groupName);
    case "applicant":
      return collator.compare(a.creatorName, b.creatorName);
    case "amount":
      return Math.abs(a.amount) - Math.abs(b.amount);
    case "createdAt":
      return Date.parse(a.createdAt) - Date.parse(b.createdAt);
  }
}

/**
 * Returns a sorted copy. Ties fall back to the oldest submission first, then
 * the id, so the order is stable for every key and direction.
 */
export function sortQueueRows(
  rows: readonly QueueRow[],
  key: QueueSortKey,
  dir: QueueSortDir,
): QueueRow[] {
  const sign = dir === "asc" ? 1 : -1;
  return [...rows].sort((a, b) => {
    const primary = compareByKey(a, b, key) * sign;
    if (primary !== 0) return primary;
    const byAge = Date.parse(a.createdAt) - Date.parse(b.createdAt);
    if (byAge !== 0) return byAge;
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  });
}

/** Next sort state after clicking a column: same key flips, new key starts ascending. */
export function nextQueueSort(
  current: { key: QueueSortKey; dir: QueueSortDir },
  clicked: QueueSortKey,
): { key: QueueSortKey; dir: QueueSortDir } {
  if (current.key !== clicked) return { key: clicked, dir: "asc" };
  return { key: clicked, dir: current.dir === "asc" ? "desc" : "asc" };
}

/**
 * Ledger URL for a group and fiscal year (`/ledger?group=<id>&year=<fy>`).
 * Each part is skipped when it is unknown; `/ledger` opens the default view.
 */
export function ledgerHref(target: {
  groupId?: string | null;
  fiscalYear?: number | null;
}): string {
  const params = new URLSearchParams();
  if (target.groupId) params.set("group", target.groupId);
  if (typeof target.fiscalYear === "number") {
    params.set("year", String(target.fiscalYear));
  }
  const query = params.toString();
  return query === "" ? "/ledger" : `/ledger?${query}`;
}

/**
 * Link for the "N more rows" note. The group and the year are included only
 * when every loaded row shares one; rows beyond the limit are unknown, so the
 * link is a starting point, not a guarantee.
 */
export function overflowLedgerHref(rows: readonly QueueRow[]): string {
  const groupIds = new Set(rows.map((row) => row.groupId));
  const years = new Set(rows.map((row) => row.fiscalYear));
  const [groupId] = groupIds;
  const [fiscalYear] = years;
  return ledgerHref({
    groupId: groupIds.size === 1 ? groupId : null,
    fiscalYear: years.size === 1 ? fiscalYear : null,
  });
}
