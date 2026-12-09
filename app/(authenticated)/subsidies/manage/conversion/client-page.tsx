"use client";

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { ConversionPreviewDialog } from "@/components/subsidy/conversion-preview-dialog";
import { conversionMessages } from "@/lib/subsidy-conversion";
import type { Inventory } from "@/lib/subsidy-conversion";
import { ErrorState } from "@/components/feedback/error-state";

const classes: Record<string, string> = {
  convertible: "移行可能", needs_manual_action: "事前対応が必要", not_convertible: "移行対象外",
};
const reasons: Record<string, string> = {
  no_money: "経費申請を紐付けずに移行できます",
  approved_no_purchase: "購入前の状態で移行できます",
  approved_with_candidate: "購入に対応する経費申請を確認してください",
  unexecuted_with_candidate: "立替に対応する経費申請を確認してください",
  purchase_not_filed: "購入に対応する経費申請を登録してください",
  receipt_without_actual: "領収書に対応する経費申請を確認してください",
  reimbursement_not_filed: "返金する場合は、先に経費申請を登録してください",
  move_back_to_approved: conversionMessages.subsidy_conversion_move_back_required,
  submitted_stays_legacy: "旧方式のまま完了してください",
  paid_stays_legacy: "旧方式で完了したため移行対象外です",
  terminal_no_money: "終了した申請は移行対象外です",
  legacy_fk_transactions: "旧方式の取引の紐付けを管理者に確認してください",
  inconsistent_legacy_state: "申請の状態を管理者に確認してください",
  unexecuted_no_purchase: "紐付ける購入がないため移行対象外です",
  already_linked: "新しい管理方式で管理されています",
  approved_amount_missing: "算定額を登録してください",
  soft_deleted: "削除済みの申請です",
};

export function ConversionInventory({ inventory, profiles, groups }: {
  inventory: Inventory; profiles: Record<string, string>; groups: Record<string, string>;
}) {
  const [selected, setSelected] = useState<string | null>(null);
  const item = inventory.items.find((row) => row.id === selected);
  const name = (values: Record<string, string>, id: string | null) => (id && values[id]) || "—";
  return (
    <div className="space-y-5">
      <p>{inventory.fiscal_year_id != null && `${inventory.fiscal_year_id}年度 / `}{inventory.flag_enabled ? "新しい管理方式は有効です" : "新しい管理方式は無効です。プレビューを確認できます。"}</p>
      <p>削除済みは管理者のみ表示</p>
      {inventory.items.some((row) => row.deleted) && <p>削除済み（{inventory.items.filter((row) => row.deleted).length}件・管理者のみ）</p>}
      {inventory.summary.length === 0 && <p>対象の申請はありません。</p>}
      {[...new Set(inventory.summary.map((row) => row.class))].map((classification) => {
        const rows = inventory.items.filter((row): row is Extract<Inventory["items"][number], { deleted: false }> => !row.deleted && row.class === classification);
        if (rows.length === 0) return null;
        return <section key={classification} className="space-y-2 rounded-lg border p-4">
          <h2 className="font-semibold">{classes[classification] ?? "要確認"}（{rows.length}件）</h2>
          {rows.map((row) => (
            <div key={row.id} className="flex flex-wrap items-center justify-between gap-2 border-t py-2">
              <div>
                <p>{row.name} / {name(groups, row.accounting_group_id)}</p>
                <p className="text-sm text-muted-foreground">{reasons[row.reason] ?? "移行条件を確認してください"}</p>
                {row.possible_double_count && <p className="text-sm">経費申請と二重計上されている可能性があります</p>}
              </div>
              {row.reason !== "already_linked" && <Button variant="outline" onClick={() => setSelected(row.id)}>プレビュー</Button>}
            </div>
          ))}
        </section>;
      })}
      {item && !item.deleted && <ConversionPreviewDialog key={JSON.stringify(item)} item={item}
        year={inventory.fiscal_year_id} flag={inventory.flag_enabled} applicant={name(profiles, item.applicant_id)}
        group={name(groups, item.accounting_group_id)} onClose={() => setSelected(null)} />}
    </div>
  );
}

export function ConversionInventoryState({ inventory, profiles, groups }: {
  inventory: Inventory | null;
  profiles: Record<string, string>;
  groups: Record<string, string>;
}) {
  if (!inventory) return <ErrorState title="移行対象を取得できませんでした" description="ページを再読み込みしてください。" />;
  return <ConversionInventory inventory={inventory} profiles={profiles} groups={groups} />;
}
