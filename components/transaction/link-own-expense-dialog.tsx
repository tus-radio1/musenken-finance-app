"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { linkExistingSubsidyPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { SubsidyLinkChecklist } from "@/components/transaction/subsidy-link-checklist";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { buildLinkOwnExpenseInput, type ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";
import { purchaseAllocationsSubmittable, type PurchaseAllocation } from "@/lib/subsidy-purchase";

const CONFLICT_KEYS = ["subsidy_purchase_conflict", "subsidy_status_conflict"];

type Props = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  transaction: { id: string; version?: number; amount: number; description: string | null; accounting_group_id?: string | null };
  /** The applicant's own active subsidy items; the checklist classifies each one. */
  items: ExpenseSubsidyItem[];
  groups: { id: string; name: string }[];
  /** The item read failed: say so instead of showing an empty list. */
  itemsLoadError?: boolean;
};

/**
 * Links the applicant's own pending 経費申請 to their subsidy items after
 * filing (issue #215). The accounting group is the expense's own and cannot be
 * switched here; the RPC re-checks everything on submit.
 */
export function LinkOwnExpenseDialog({ open, onOpenChange, transaction, items, groups, itemsLoadError = false }: Props) {
  const router = useRouter();
  const [allocations, setAllocations] = useState<PurchaseAllocation[]>([]);
  const [pending, setPending] = useState(false);
  const receiptAmount = Math.abs(transaction.amount);
  const groupId = transaction.accounting_group_id ?? "";
  const submittable = allocations.length > 0 && purchaseAllocationsSubmittable(allocations, receiptAmount);

  const close = (): void => {
    onOpenChange(false);
    setAllocations([]);
  };
  const submit = async (): Promise<void> => {
    const input = buildLinkOwnExpenseInput(transaction, items, allocations);
    if (!input || !submittable || pending) return;
    setPending(true);
    try {
      const result = await linkExistingSubsidyPurchase(input);
      if ("error" in result) {
        toast.error(result.error);
        if (CONFLICT_KEYS.includes(result.errorKey ?? "")) { close(); router.refresh(); }
        return;
      }
      toast.success("支援金品目に紐付けました");
      close();
      router.refresh();
      window.dispatchEvent(new Event("ledger-refresh"));
    } catch {
      toast.error("購入操作に失敗しました。再読み込みしてください");
    } finally { setPending(false); }
  };

  return <Dialog open={open} onOpenChange={(value) => { if (!pending) { if (value) onOpenChange(true); else close(); } }}>
    <DialogContent className={`${DIALOG_WIDTH_CLASS.form} max-h-[90vh] overflow-y-auto`}>
      <DialogHeader>
        <DialogTitle>支援金品目に紐付け</DialogTitle>
        <DialogDescription>
          「{transaction.description ?? ""}」に含まれる支援金の品目を選び、実際に支払った金額を入力してください。会計グループはこの経費申請と同じものに固定されています。
        </DialogDescription>
      </DialogHeader>
      {itemsLoadError
        ? <p role="alert" className="text-sm text-destructive">支援金品目の取得に失敗しました。再読み込みしてください</p>
        : items.length === 0
        ? <p className="text-sm text-muted-foreground">紐付けできる支援金の申請がありません</p>
        : <SubsidyLinkChecklist items={items} allocations={allocations} onChange={setAllocations}
          selectedGroupId={groupId} onSelectGroup={() => undefined} groups={groups} receiptAmount={receiptAmount} />}
      <DialogFooter>
        <Button type="button" variant="outline" onClick={close} disabled={pending}>キャンセル</Button>
        <Button type="button" onClick={() => void submit()} disabled={!submittable || pending}>{pending ? "処理中..." : "紐付ける"}</Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>;
}
