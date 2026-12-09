"use client";

/**
 * 支援金管理画面: 品目ごとの支援課入金の集計と履歴 (PR7 spec 8.2)。
 * 実受領額・入金確認待ちは実際に登録された入金だけを集計する。受領見込み額は
 * 計算・表示しない (Q4 = C)。入金の一部を閲覧できないときは数値を出さない。
 */

import { Receipt } from "lucide-react";
import { Button } from "@/components/ui/button";
import { formatAuditTimestamp } from "@/lib/audit-log-display";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import {
  GRANT_NO_EXPECTED_MESSAGE,
  GRANT_UNAVAILABLE_MESSAGE,
  canCompleteWithExistingGrants,
  grantEntryLabel,
  grantExpectedItems,
  type GrantHistoryEntry,
  type ItemGrantSummary,
} from "@/lib/subsidy-grant";

export type GrantHistoryItem = {
  id: string;
  name: string;
  status: string;
  filing_locked: boolean;
  requested_amount: number;
  approved_amount: number | null;
};

type Props = {
  item: GrantHistoryItem;
  /** null: the grant read failed (error state, never zero totals). */
  summary: ItemGrantSummary | null;
  /** Confirmed purchase total; null when a purchase is unreadable. */
  confirmedPurchaseTotal: number | null;
  canManage: boolean;
  isAdmin: boolean;
  /** Data is being refreshed after a change: every action waits for it. */
  controlsDisabled: boolean;
  onConfirm: (entry: GrantHistoryEntry) => void;
  onCancel: (entry: GrantHistoryEntry) => void;
  onVoid: (entry: GrantHistoryEntry) => void;
  onComplete: () => void;
};

const STATE_CLASSES: Record<string, string> = {
  pending: "border-info/50 bg-info text-info-foreground",
  received: "border-success/50 bg-success text-success-foreground",
};

function amountText(value: number | null): string {
  return value === null ? "未登録" : formatCurrency(value);
}

function itemAllocation(entry: GrantHistoryEntry, itemId: string): number | null {
  return entry.allocations.find((row) => row.itemId === itemId)?.allocatedAmount ?? null;
}

export function GrantHistory({ item, summary, confirmedPurchaseTotal, canManage, isAdmin, controlsDisabled, onConfirm, onCancel, onVoid, onComplete }: Props) {
  const available = summary?.available === true;
  const clubBurden = available && confirmedPurchaseTotal !== null ? confirmedPurchaseTotal - summary.receivedTotal : null;
  return (
    <section className="space-y-2" aria-label={`${item.name}の支援課入金`}>
      <h3 className="font-medium">支援課入金</h3>
      {!summary && <p role="alert" className="text-destructive">入金情報を取得できませんでした。再読み込みしてください</p>}
      {summary && (
        <dl className="grid grid-cols-2 gap-x-4 gap-y-1 sm:grid-cols-3">
          <div><dt className="text-muted-foreground">申請額</dt><dd>{formatCurrency(item.requested_amount)}</dd></div>
          <div><dt className="text-muted-foreground">算定額</dt><dd>{amountText(item.approved_amount)}</dd></div>
          <div><dt className="text-muted-foreground">実購入額</dt><dd>{confirmedPurchaseTotal === null ? "確認できません" : formatCurrency(confirmedPurchaseTotal)}</dd></div>
          <div><dt className="text-muted-foreground">実受領額</dt><dd>{available ? formatCurrency(summary.receivedTotal) : GRANT_UNAVAILABLE_MESSAGE}</dd></div>
          <div><dt className="text-muted-foreground">入金確認待ち</dt><dd>{available ? formatCurrency(summary.pendingTotal) : GRANT_UNAVAILABLE_MESSAGE}</dd></div>
          <div>
            <dt className="text-muted-foreground">部費負担{item.status === "paid" ? "" : "（未完了時は暫定）"}</dt>
            <dd>{clubBurden === null ? "確認できません" : formatCurrency(clubBurden)}</dd>
          </div>
        </dl>
      )}
      <p className="text-xs text-muted-foreground">{GRANT_NO_EXPECTED_MESSAGE}</p>
      {available && summary.correctionInProgress && (
        <p className="text-xs">
          <span className="mr-1 rounded border border-warning/50 bg-warning px-1 text-warning-foreground">修正中</span>
          確認済みの入金があり、品目はまだ受領済ではありません（分割入金の途中、または受領済から戻した品目）。入金記録は保持されています。追加の入金がない場合は「記録済みの入金で受領を完了」で受領を完了します。
        </p>
      )}
      {canManage && canCompleteWithExistingGrants(summary, item) && (
        <Button type="button" size="sm" variant="outline" disabled={controlsDisabled} onClick={onComplete}>記録済みの入金で受領を完了</Button>
      )}
      {summary && summary.history.length === 0 && <p className="text-muted-foreground">入金の記録はありません</p>}
      {summary && summary.history.length > 0 && (
        <ul className="space-y-1">
          {summary.history.map((entry) => {
            const receiptUrl = getReceiptViewUrl(entry.receiptUrl);
            const actionable = canManage && !controlsDisabled && grantExpectedItems(entry) !== null;
            return (
              <li key={entry.transactionId} className="space-y-1 rounded-md border p-2" aria-label={`入金 ${formatStoredDate(entry.date)} ${formatCurrency(entry.amount)}`}>
                <p className="flex flex-wrap items-center gap-x-2">
                  <span>{formatStoredDate(entry.date)}</span>
                  <span>入金額 {formatCurrency(entry.amount)}</span>
                  <span>この品目への配分 {amountText(itemAllocation(entry, item.id))}</span>
                  <span>財布: {entry.walletName ?? "不明"}</span>
                  <span className={`rounded border px-1 text-[11px] ${STATE_CLASSES[entry.state] ?? "bg-muted text-muted-foreground"}`}>{grantEntryLabel(entry.state)}</span>
                  {receiptUrl && (
                    <a href={receiptUrl} target="_blank" rel="noopener noreferrer" className="inline-flex items-center text-primary hover:underline">
                      <Receipt className="mr-1 h-3.5 w-3.5" aria-hidden="true" />証憑
                    </a>
                  )}
                </p>
                <p className="text-muted-foreground">
                  登録: {entry.createdByName ?? "不明"}
                  {entry.approvedByName ? ` / 確認: ${entry.approvedByName}${entry.approvedAt ? `（${formatAuditTimestamp(entry.approvedAt)}）` : ""}` : ""}
                  {entry.allocations.length > 1 ? ` / ${entry.allocations.length}品目に配分` : ""}
                  {entry.rejectedReason ? ` / 理由: ${entry.rejectedReason}` : ""}
                </p>
                {actionable && entry.state === "pending" && (
                  <div className="flex flex-wrap gap-2">
                    <Button type="button" size="sm" onClick={() => onConfirm(entry)}>入金を確認</Button>
                    <Button type="button" size="sm" variant="outline" onClick={() => onCancel(entry)}>取消</Button>
                  </div>
                )}
                {actionable && isAdmin && entry.state === "received" && (
                  <Button type="button" size="sm" variant="outline" onClick={() => onVoid(entry)}>記録を訂正</Button>
                )}
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
