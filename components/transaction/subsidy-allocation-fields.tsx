"use client";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { EXPENSE_SUBSIDY_NOTICE_MESSAGES } from "@/lib/expense-subsidy-items";
import { isPreApprovalSubsidyStatus } from "@/lib/status-display";
import { allocationTotal, purchaseRemainder, type EligiblePurchaseItem, type PurchaseAllocation } from "@/lib/subsidy-purchase";

export function SubsidyAllocationFields({ items, allocations, onChange, receiptAmount, allowAdd = true }: {
  items: (Pick<EligiblePurchaseItem, "id" | "name" | "requested_amount" | "approved_amount"> & { status?: string | null })[]; allocations: PurchaseAllocation[];
  onChange: (rows: PurchaseAllocation[]) => void; receiptAmount: number; allowAdd?: boolean;
}) {
  const update = (index: number, patch: Partial<PurchaseAllocation>): void => onChange(allocations.map((row, i) => i === index ? { ...row, ...patch } : row));
  const remainder = purchaseRemainder(receiptAmount, allocations);
  return <fieldset className="min-w-0 space-y-3 rounded-md border p-3 md:col-span-2">
    <legend className="px-1 font-medium">支援金品目への内訳</legend>
    {allocations.map((row, index) => <div key={row.subsidy_item_id} className="space-y-2 border-b pb-3">
      <label className="block">品目
        <select aria-label={`品目 ${index + 1}`} value={row.subsidy_item_id} disabled={!allowAdd} onChange={(e) => update(index, { subsidy_item_id: e.target.value })} className="block w-full rounded border p-2">
          {items.filter((item) => item.id === row.subsidy_item_id || !allocations.some((a) => a.subsidy_item_id === item.id)).map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
        </select>
      </label>
      {items.filter((i) => i.id === row.subsidy_item_id).map((i) => <div key={i.id}>
        <p className="text-xs text-muted-foreground">申請額: ¥{i.requested_amount.toLocaleString()} / 算定額: {i.approved_amount == null ? "未設定" : `¥${i.approved_amount.toLocaleString()}`}</p>
        {i.status && isPreApprovalSubsidyStatus(i.status) && <p className="text-xs text-warning-foreground">{EXPENSE_SUBSIDY_NOTICE_MESSAGES.pre_approval}</p>}
      </div>)}
      <div className="grid grid-cols-3 gap-2">
        <label>内訳金額 (円)<Input aria-label={`内訳金額 ${index + 1}`} type="number" min="1" step="1" value={row.allocated_amount || ""} onChange={(e) => update(index, { allocated_amount: Number(e.target.value) })} /></label>
        <label>数量<Input aria-label={`数量 ${index + 1}`} type="number" min="0.001" step="0.001" value={row.actual_quantity ?? ""} onChange={(e) => update(index, { actual_quantity: e.target.value === "" ? null : Number(e.target.value) })} /></label>
        <label>単価 (円)<Input aria-label={`単価 ${index + 1}`} type="number" min="0" step="1" value={row.actual_unit_price ?? ""} onChange={(e) => update(index, { actual_unit_price: e.target.value === "" ? null : Number(e.target.value) })} /></label>
      </div>
      <label>購入メモ<Input aria-label={`購入メモ ${index + 1}`} maxLength={500} value={row.purchase_note ?? ""} onChange={(e) => update(index, { purchase_note: e.target.value || null })} /></label>
      {allowAdd && <Button type="button" variant="outline" onClick={() => onChange(allocations.filter((_, i) => i !== index))}>内訳を削除</Button>}
    </div>)}
    {allowAdd && items.some((i) => !allocations.some((a) => a.subsidy_item_id === i.id)) && <Button type="button" variant="outline" onClick={() => {
      const item = items.find((i) => !allocations.some((a) => a.subsidy_item_id === i.id));
      if (item) onChange([...allocations, { subsidy_item_id: item.id, allocated_amount: 0 }]);
    }}>品目を追加</Button>}
    <dl className="text-sm space-y-1">
      <div>領収書の金額: ¥{Math.abs(receiptAmount || 0).toLocaleString()}</div>
      <div>内訳の合計: ¥{allocationTotal(allocations).toLocaleString()}</div>
      <div>支援金対象外の経費: ¥{remainder.toLocaleString()}（部費で負担する部分）</div>
    </dl>
    {remainder < 0 && <p role="alert" className="text-destructive">内訳の合計が領収書の金額を超えています</p>}
  </fieldset>;
}
