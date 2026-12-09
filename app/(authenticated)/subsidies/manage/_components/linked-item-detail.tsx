"use client";

/**
 * 支援金管理画面: 購入連携のある申請の詳細 (PR6)。
 * 紐付いた購入、支援課入金 (PR7)、支援課への提出記録 (会計・管理者のみ閲覧可) を表示する。
 * 提出記録の領収書は、取引の閲覧権限を確認する既存の領収書ルート経由で開く。
 */

import type { ReactNode } from "react";
import { Receipt } from "lucide-react";
import { StatusBadge } from "@/components/status-badge";
import { CorrectAllocationDialog } from "@/components/subsidy/correct-allocation-dialog";
import { formatAuditTimestamp } from "@/lib/audit-log-display";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import { getStatusDisplay } from "@/lib/status-display";
import type { ItemFiling, LinkedItemDetail as LinkedItemDetailData } from "@/lib/subsidy-filing-data";

type Props = {
  itemName: string;
  detail: LinkedItemDetailData | null;
  /** null: the filing read failed (error state, never "no filings"). */
  filings: ItemFiling[] | null;
  canCorrect: boolean;
  /** 支援課入金の集計と履歴 (PR7). */
  grantSection?: ReactNode;
};

/** 確認済み wording needs both the partial flag and the acknowledgement. */
export function partialPurchaseLabel(totals: Pick<ItemFiling["totals"], "partialPurchase" | "partialPurchaseConfirmed">): string {
  if (!totals.partialPurchase) return "";
  return totals.partialPurchaseConfirmed ? " / 一部購入（確認済み）" : " / 一部購入";
}

function FilingRecord({ filing }: { filing: ItemFiling }) {
  return (
    <li className="space-y-1 rounded-md border p-2">
      <p className="font-medium">
        第{filing.filingNo}回 / {formatAuditTimestamp(filing.filedAt)} / 提出者: {filing.filedByName ?? "不明"}
      </p>
      <p className="text-muted-foreground">
        提出前の状況: {getStatusDisplay("subsidy", filing.fromStatus).label}
        {filing.reason ? ` / 理由: ${filing.reason}` : ""}
      </p>
      <p>
        確認済み購入額 {formatCurrency(filing.totals.confirmedPurchaseTotal)} / 申請額 {filing.totals.requestedAmount === null ? "未登録" : formatCurrency(filing.totals.requestedAmount)}
        {" "}/ 算定額 {filing.totals.approvedAmount === null ? "未登録" : formatCurrency(filing.totals.approvedAmount)}
        {partialPurchaseLabel(filing.totals)}
      </p>
      <ul className="space-y-0.5 pl-4">
        {filing.purchases.map((purchase) => {
          const receiptUrl = getReceiptViewUrl(purchase.receiptUrl);
          return (
            <li key={purchase.transactionId} className="flex flex-wrap items-center gap-x-2">
              <span>{purchase.date ? formatStoredDate(purchase.date) : "-"}</span>
              <span>{purchase.description ?? "-"}</span>
              <span>領収書 {formatCurrency(purchase.amount)} のうち {formatCurrency(purchase.allocatedAmount)}</span>
              {receiptUrl && (
                <a href={receiptUrl} target="_blank" rel="noopener noreferrer" className="inline-flex items-center text-primary hover:underline">
                  <Receipt className="mr-1 h-3.5 w-3.5" aria-hidden="true" />領収書
                </a>
              )}
            </li>
          );
        })}
      </ul>
    </li>
  );
}

export function LinkedItemDetail({ itemName, detail, filings, canCorrect, grantSection }: Props) {
  return (
    <div className="space-y-3 text-sm" aria-label={`${itemName}の購入と提出記録`}>
      <section className="space-y-1">
        <h3 className="font-medium">紐付いている購入</h3>
        {!detail && <p role="alert" className="text-destructive">購入を取得できませんでした。再読み込みしてください</p>}
        {detail && detail.purchases.length === 0 && <p className="text-muted-foreground">紐付いている購入はありません</p>}
        {detail && detail.purchases.length > 0 && (
          <ul className="space-y-1">
            {detail.purchases.map((purchase) => (
              <li key={purchase.transactionId} className="flex flex-wrap items-center gap-x-2 gap-y-1">
                {purchase.visible ? <>
                  <span>{purchase.date ? formatStoredDate(purchase.date) : "-"}</span>
                  <span>{purchase.description ?? "-"}</span>
                  <span>領収書 {purchase.amount === null ? "-" : formatCurrency(purchase.amount)} のうち {formatCurrency(purchase.allocatedAmount)}</span>
                  <StatusBadge status={purchase.approvalStatus ?? "pending"} className="text-xs" />
                  {canCorrect && purchase.approvalStatus === "refunded" && purchase.link && purchase.version !== null && purchase.amount !== null && (
                    <CorrectAllocationDialog
                      transactionId={purchase.transactionId}
                      version={purchase.version}
                      receiptAmount={purchase.amount}
                      link={purchase.link}
                      description={purchase.description}
                    />
                  )}
                </> : (
                  <span className="text-muted-foreground">閲覧できないか削除された購入（配分 {formatCurrency(purchase.allocatedAmount)}）</span>
                )}
              </li>
            ))}
          </ul>
        )}
      </section>
      {grantSection}
      <section className="space-y-1">
        <h3 className="font-medium">支援課への提出記録</h3>
        {filings === null && <p role="alert" className="text-destructive">提出記録を取得できませんでした。再読み込みしてください</p>}
        {filings !== null && filings.length === 0 && <p className="text-muted-foreground">提出記録はありません</p>}
        {filings !== null && filings.length > 0 && (
          <ol className="space-y-2">
            {filings.map((filing) => <FilingRecord key={filing.id} filing={filing} />)}
          </ol>
        )}
      </section>
    </div>
  );
}
