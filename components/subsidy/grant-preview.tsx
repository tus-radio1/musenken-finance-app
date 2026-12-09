"use client";

/**
 * 支援課入金の操作の確認結果 (dry-run) の表示 (PR7)。
 * DB が返した見込みの状態と実受領額だけを表示し、受領見込み額は計算しない。
 */

import { formatCurrency } from "@/lib/format";
import { getStatusDisplay } from "@/lib/status-display";
import {
  grantBlockerMessage,
  grantWarningMessage,
  uniqueGrantWarnings,
  type GrantResult,
} from "@/lib/subsidy-grant";

type Props = {
  result: GrantResult;
  names: Map<string, string>;
  /** Received totals before the operation, when known, to show the delta. */
  receivedBefore?: Map<string, number>;
  label: string;
};

export function GrantPreview({ result, names, receivedBefore, label }: Props) {
  const warnings = uniqueGrantWarnings(result.warnings);
  return (
    <section aria-label={label} className="space-y-2 rounded-md border p-3 text-sm">
      <p className="font-semibold">確認結果: {result.can_execute ? "実行できます" : "このままでは実行できません"}</p>
      <ul className="space-y-1">
        {result.items.map((item) => {
          const before = receivedBefore?.get(item.id);
          return (
            <li key={item.id}>
              {names.get(item.id) ?? "閲覧できない品目"}（{getStatusDisplay("subsidy", item.status).label}）:
              {" "}実受領額 {before !== undefined && before !== item.received_total ? `${formatCurrency(before)} → ` : ""}{formatCurrency(item.received_total)}
              {" "}/ 入金確認待ち {formatCurrency(item.pending_grant_total)}
              {item.correction_in_progress && <span className="ml-1 rounded border border-warning/50 bg-warning px-1 text-[11px] text-warning-foreground">修正中</span>}
            </li>
          );
        })}
      </ul>
      {warnings.length > 0 && (
        <ul className="list-disc space-y-1 pl-5 text-warning-foreground">
          {warnings.map((warning) => <li key={warning}>{grantWarningMessage(warning)}</li>)}
        </ul>
      )}
      {result.blockers.length > 0 && (
        <div className="space-y-1 text-destructive">
          {result.blockers.map((blocker, index) => (
            <p key={`${blocker.code}-${blocker.subsidy_item_id ?? "all"}-${index}`}>
              {blocker.subsidy_item_id && names.get(blocker.subsidy_item_id) ? `${names.get(blocker.subsidy_item_id)}: ` : ""}
              {grantBlockerMessage(blocker.code)}
            </p>
          ))}
        </div>
      )}
    </section>
  );
}
