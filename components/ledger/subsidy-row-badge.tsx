/**
 * Badge shown before the description of subsidy-related ledger rows
 * (Issue #90). Shared by the desktop table and the mobile cards.
 */

import { Badge } from "@/components/ui/badge";
import { cn } from "@/lib/utils";
import type { LedgerTransaction } from "@/lib/ledger";
import {
  UNEXECUTED_SUBSIDY_BADGE_LABEL,
  UNEXECUTED_SUBSIDY_STATUS,
} from "@/lib/ledger-subsidy";

type SubsidyBadgeRow = Pick<
  LedgerTransaction,
  "is_subsidy" | "subsidy_status" | "subsidy_link"
>;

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

  if (
    link.role === "purchase" &&
    link.items.every((item) => item.status === UNEXECUTED_SUBSIDY_STATUS)
  ) {
    return { label: UNEXECUTED_SUBSIDY_BADGE_LABEL, excluded: true };
  }

  const prefix = link.role === "grant" ? "支援金入金" : "支援金";
  const [first, ...rest] = link.items;
  const others = rest.length > 0 ? ` ほか${rest.length}件` : "";
  return {
    label: `${prefix}: ${first.name ?? HIDDEN_ITEM_NAME}${others}`,
    excluded: false,
  };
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
  return (
    <Badge
      variant="secondary"
      className={cn(
        "mr-1 border-none",
        badge.excluded
          ? "bg-muted text-muted-foreground hover:bg-muted"
          : "bg-info text-info-foreground hover:bg-info",
        className,
      )}
    >
      {badge.label}
    </Badge>
  );
}
