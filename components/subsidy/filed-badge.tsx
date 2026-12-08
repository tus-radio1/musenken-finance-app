/**
 * 支援課へ提出済みの購入連携申請に付ける表示 (PR6)。
 * 申請者には品目の状態だけを見せ、提出記録 (管理者向け) は表示しない。
 */

import type { SubsidyItem } from "./types";

export function isFiledLinkedItem(item: Pick<SubsidyItem, "ledger_mode" | "filing_locked">): boolean {
  return item.ledger_mode === "linked" && item.filing_locked === true;
}

export function FiledBadge() {
  return (
    <span className="ml-1 inline-block rounded border border-warning/50 bg-warning px-1.5 text-xs text-warning-foreground">
      提出済
    </span>
  );
}
