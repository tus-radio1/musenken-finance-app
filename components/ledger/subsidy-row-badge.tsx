/**
 * Badge shown before the description of subsidy-related ledger rows
 * (Issue #90). Shared by the desktop table and the mobile cards.
 */

import { purchaseRemainder, allocationTotal } from "@/lib/subsidy-purchase";
import { Badge } from "@/components/ui/badge";
import { cn } from "@/lib/utils";
import type { LedgerTransaction } from "@/lib/ledger";
import {
  UNEXECUTED_SUBSIDY_BADGE_LABEL,
  UNEXECUTED_SUBSIDY_STATUS,
  excludedPurchaseBadgeLabel,
} from "@/lib/ledger-subsidy";
import { SUBSIDY_STATUS_DISPLAY, isPreApprovalSubsidyStatus } from "@/lib/status-display";

type SubsidyBadgeRow = Pick<
  LedgerTransaction,
  "is_subsidy" | "subsidy_status" | "subsidy_link"
> & { amount?: number };

/** Shown in place of an item name the caller cannot read. */
const HIDDEN_ITEM_NAME = "閲覧できない項目";

type SubsidyBadge = { label: string; excluded: boolean };

/** Badge label for a ledger row, or null when the row is not subsidy-related. */
export function getSubsidyRowBadge(row: SubsidyBadgeRow): SubsidyBadge | null {
  if (row.is_subsidy) {
    return row.subsidy_status === UNEXECUTED_SUBSIDY_STATUS
      ? { label: UNEXECUTED_SUBSIDY_BADGE_LABEL, excluded: true }
      : { label: "支援金", excluded: false };
  }

  const link = row.subsidy_link;
  if (!link || link.items.length === 0) return null;

  const excludedLabel = link.role === "purchase" ? excludedPurchaseBadgeLabel(link.items) : null;
  if (excludedLabel) return { label: excludedLabel, excluded: true };

  const prefix = link.role === "grant" ? "支援金入金" : "支援金";
  const [first, ...rest] = link.items;
  const others = rest.length > 0 ? ` ほか${rest.length}件` : "";
  return {
    label: `${prefix}: ${first.name ?? HIDDEN_ITEM_NAME}${others}`,
    excluded: false,
  };
}

/** 「（受付済）」 after the name of an item the 支援課 has not decided yet. */
function preApprovalSuffix(status: string | null | undefined): string {
  return status && isPreApprovalSubsidyStatus(status)
    ? `（${SUBSIDY_STATUS_DISPLAY[status as keyof typeof SUBSIDY_STATUS_DISPLAY].label}）`
    : "";
}

export function SubsidyRowBadge({
  row,
  className,
}: {
  row: SubsidyBadgeRow;
  className?: string;
}) {
  const badge = getSubsidyRowBadge(row);
  if (!badge) return null;
  const content = (
    <Badge
      variant="secondary"
      className={cn(
        "mr-1 max-w-full whitespace-normal break-all border-none",
        badge.excluded
          ? "bg-muted text-muted-foreground hover:bg-muted"
          : "bg-info text-info-foreground hover:bg-info",
        className,
      )}
    >
      {badge.label}
    </Badge>
  );
  if (row.subsidy_link?.role !== "purchase") return content;
  return <details className="inline-block min-w-0 max-w-full overflow-hidden text-sm whitespace-normal break-words"><summary className="min-w-0 max-w-full cursor-pointer">{content}</summary>
    {row.amount != null && <p>領収書の金額: ¥{Math.abs(row.amount).toLocaleString()} / 内訳の合計: ¥{allocationTotal(row.subsidy_link.items.map((i) => ({ allocated_amount: i.allocated_amount ?? 0 }))).toLocaleString()} / 支援金対象外の経費: ¥{purchaseRemainder(row.amount, row.subsidy_link.items.map((i) => ({ allocated_amount: i.allocated_amount ?? 0 }))).toLocaleString()}（部費で負担する部分）</p>}
    <ul>{row.subsidy_link.items.map((i) => <li key={i.id}>{i.name ?? HIDDEN_ITEM_NAME}{preApprovalSuffix(i.status)}: ¥{i.allocated_amount?.toLocaleString() ?? "—"}{i.actual_quantity != null ? ` / 数量 ${i.actual_quantity}` : ""}{i.actual_unit_price != null ? ` / 単価 ¥${i.actual_unit_price}` : ""}{i.purchase_note ? ` / ${i.purchase_note}` : ""}</li>)}</ul>
  </details>;
}
