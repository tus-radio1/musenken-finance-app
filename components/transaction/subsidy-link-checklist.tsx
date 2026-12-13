"use client";

import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import {
  EXPENSE_SUBSIDY_NOTICE_MESSAGES,
  classifyExpenseSubsidyItem,
  toggleExpenseSubsidyAllocation,
  type ExpenseSubsidyItem,
} from "@/lib/expense-subsidy-items";
import { SUBSIDY_STATUS_DISPLAY } from "@/lib/status-display";
import { allocationTotal, purchaseRemainder, type PurchaseAllocation } from "@/lib/subsidy-purchase";

type Props = {
  items: ExpenseSubsidyItem[];
  allocations: PurchaseAllocation[];
  onChange: (rows: PurchaseAllocation[]) => void;
  selectedGroupId: string;
  /** Called when the first checked item decides the group of a form that has none yet. */
  onSelectGroup: (groupId: string) => void;
  /** Groups the applicant can file into (the form's group options). */
  groups: { id: string; name: string }[];
  receiptAmount: number;
};

const yen = (value: number): string => `¥${value.toLocaleString()}`;

/** 経費申請 form panel: all of the applicant's active subsidy items, with a reason for each one that cannot be linked. */
export function SubsidyLinkChecklist({ items, allocations, onChange, selectedGroupId, onSelectGroup, groups, receiptAmount }: Props) {
  const fileableGroupIds = groups.map((g) => g.id);
  const update = (itemId: string, patch: Partial<PurchaseAllocation>): void =>
    onChange(allocations.map((row) => row.subsidy_item_id === itemId ? { ...row, ...patch } : row));
  const remainder = purchaseRemainder(receiptAmount, allocations);

  const toggle = (item: ExpenseSubsidyItem, checked: boolean): void => {
    onChange(toggleExpenseSubsidyAllocation(allocations, item.id, checked));
    if (checked && !selectedGroupId) onSelectGroup(item.accounting_group_id);
  };

  return <fieldset className="min-w-0 space-y-3 rounded-md border p-3 md:col-span-2">
    <legend className="px-1 font-medium">あなたの支援金申請（この領収書に含まれる品目を選択）</legend>
    <ul className="space-y-3">
      {items.map((item) => {
        const row = allocations.find((a) => a.subsidy_item_id === item.id);
        const result = classifyExpenseSubsidyItem(item, selectedGroupId, fileableGroupIds);
        const checked = !!row;
        // A checked item can always be unchecked, even if the group has since been fixed elsewhere.
        const disabled = !checked && !result.linkable;
        const checkboxId = `subsidy-link-${item.id}`;
        const reasonId = `${checkboxId}-reason`;
        const groupName = groups.find((g) => g.id === item.accounting_group_id)?.name;
        return <li key={item.id} className={`space-y-2 border-b pb-3 ${disabled ? "text-muted-foreground" : ""}`}>
          <div className="flex items-start gap-2">
            <Checkbox id={checkboxId} className="mt-1" checked={checked} disabled={disabled}
              aria-describedby={(!result.linkable && disabled) || (result.linkable && result.notice) ? reasonId : undefined}
              onCheckedChange={(next) => toggle(item, next === true)} />
            <label htmlFor={checkboxId} className="min-w-0 flex-1 cursor-pointer">
              <span className="font-medium">{item.name}</span>
              <span className="ml-2 text-xs">{SUBSIDY_STATUS_DISPLAY[item.status].label}{groupName ? ` / ${groupName}` : ""}</span>
              <span className="block text-xs text-muted-foreground">申請額: {yen(item.requested_amount)} / 算定額: {item.approved_amount == null ? "未設定" : yen(item.approved_amount)}</span>
            </label>
          </div>
          {disabled && !result.linkable && <p id={reasonId} className="pl-6 text-xs">{result.message}</p>}
          {result.linkable && result.notice && <p id={reasonId} className="pl-6 text-xs text-warning-foreground">{EXPENSE_SUBSIDY_NOTICE_MESSAGES[result.notice]}</p>}
          {row && <div className="space-y-2 pl-6">
            <label className="block text-sm">内訳金額 (円)
              <Input aria-label={`内訳金額（${item.name}）`} type="number" min="1" step="1" value={row.allocated_amount || ""}
                required aria-required="true" aria-invalid={row.allocated_amount < 1} aria-describedby={`${checkboxId}-amount-hint`}
                onChange={(e) => update(item.id, { allocated_amount: Number(e.target.value) })} />
              <span id={`${checkboxId}-amount-hint`} className={`text-xs ${row.allocated_amount < 1 ? "text-destructive" : "text-muted-foreground"}`}>
                {row.allocated_amount < 1 ? "実際に支払った金額を入力してください（算定額ではありません）" : "この品目に実際に支払った金額です（算定額ではありません）"}
              </span>
            </label>
            <details className="text-sm">
              <summary className="cursor-pointer">数量・単価・購入メモ（任意）</summary>
              <div className="mt-2 grid grid-cols-2 gap-2">
                <label>数量<Input aria-label={`数量（${item.name}）`} type="number" min="0.001" step="0.001" value={row.actual_quantity ?? ""}
                  onChange={(e) => update(item.id, { actual_quantity: e.target.value === "" ? null : Number(e.target.value) })} /></label>
                <label>単価 (円)<Input aria-label={`単価（${item.name}）`} type="number" min="0" step="1" value={row.actual_unit_price ?? ""}
                  onChange={(e) => update(item.id, { actual_unit_price: e.target.value === "" ? null : Number(e.target.value) })} /></label>
                <label className="col-span-2">購入メモ<Input aria-label={`購入メモ（${item.name}）`} maxLength={500} value={row.purchase_note ?? ""}
                  onChange={(e) => update(item.id, { purchase_note: e.target.value || null })} /></label>
              </div>
            </details>
          </div>}
        </li>;
      })}
    </ul>
    <div className="text-sm space-y-1">
      <p>領収書の金額: {yen(Math.abs(receiptAmount || 0))}</p>
      <p>内訳の合計: {yen(allocationTotal(allocations))}</p>
      <p>支援金対象外の経費: {yen(remainder)}（部費で負担する部分）</p>
    </div>
    {remainder < 0 && <p role="alert" className="text-destructive">内訳の合計が領収書の金額を超えています</p>}
  </fieldset>;
}
