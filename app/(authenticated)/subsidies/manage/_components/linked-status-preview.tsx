"use client";

/**
 * 支援金管理画面: 購入連携のある申請の状況変更プレビュー (PR6)。
 * dry-run が返す集計値だけを表示し、取引の明細は扱わない。
 */

import { formatCurrency } from "@/lib/format";
import type { SubsidyLinkedEvidence, SubsidyStatus } from "@/lib/subsidy-status";

type Props = {
  evidence: SubsidyLinkedEvidence;
  to: SubsidyStatus;
  filingLockedBefore: boolean;
  filingSnapshot: "none" | "created";
};

function amountText(value: number | null): string {
  return value === null ? "未登録" : formatCurrency(value);
}

/**
 * invalid_count counts every live, non-rejected purchase that is not a
 * confirmed expense with a receipt, so it includes the pending ones, which
 * are already shown as 未承認. Only the rest needs a receipt or amount check.
 */
export function uncheckablePurchaseCount(evidence: Pick<SubsidyLinkedEvidence, "invalid_count" | "pending_count">): number {
  return Math.max(evidence.invalid_count - evidence.pending_count, 0);
}

export function LinkedStatusPreview({ evidence, to, filingLockedBefore, filingSnapshot }: Props) {
  const uncheckable = uncheckablePurchaseCount(evidence);
  return (
    <div className="space-y-2" aria-label="購入の確認状況">
      <dl className="grid grid-cols-2 gap-x-4 gap-y-1">
        <dt className="text-muted-foreground">確認済み購入額</dt>
        <dd>{formatCurrency(evidence.confirmed_total)}（{evidence.confirmed_count}件）</dd>
        <dt className="text-muted-foreground">未承認の購入</dt>
        <dd>{evidence.pending_count}件</dd>
        <dt className="text-muted-foreground">申請額</dt>
        <dd>{amountText(evidence.requested_amount)}</dd>
        <dt className="text-muted-foreground">算定額</dt>
        <dd>{amountText(evidence.approved_amount)}</dd>
        {uncheckable > 0 && <>
          <dt className="text-muted-foreground">確認できない購入</dt>
          <dd>{uncheckable}件（領収書・金額を確認してください）</dd>
        </>}
      </dl>
      {filingSnapshot === "created" && (
        <div className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-warning-foreground">
          <p className="font-medium">提出すると、この品目の購入内容は変更できなくなります</p>
          <p>提出時点の品目と購入の内容を提出記録（第{evidence.next_filing_no}回）として保存します。</p>
        </div>
      )}
      {to === "unexecuted" && (
        <p>購入は班の支出として残ります。支援金の対象からは外れますが、取引や予算の金額は変わりません。</p>
      )}
      {filingLockedBefore && to !== "receipt_submitted" && (
        <p>支援課へ提出済みのため、状況を戻しても購入内容の変更ロックは解除されません。</p>
      )}
    </div>
  );
}
