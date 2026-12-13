"use client";

import { TransactionForm } from "@/components/transaction-form";
import { Button } from "@/components/ui/button";
import { EXPENSE_SUBSIDY_NOTICE_MESSAGES } from "@/lib/expense-subsidy-items";
import { SUBSIDY_STATUS_DISPLAY, isPreApprovalSubsidyStatus } from "@/lib/status-display";
import type { EligiblePurchaseItem } from "@/lib/subsidy-purchase";

export function SubsidyPurchaseEntry({ item, items, groups, managerContext = false }: {
  item: EligiblePurchaseItem; items: EligiblePurchaseItem[]; groups: { id: string; name: string }[];
  managerContext?: boolean;
}) {
  return <div className="flex items-center justify-between gap-3 rounded border p-3">
    <span className="min-w-0">
      {item.name}<span className="ml-2 text-xs text-muted-foreground">{SUBSIDY_STATUS_DISPLAY[item.status].label}</span>
      {isPreApprovalSubsidyStatus(item.status) && <span className="block text-xs text-warning-foreground">{EXPENSE_SUBSIDY_NOTICE_MESSAGES.pre_approval}</span>}
    </span>
    <TransactionForm categories={groups} subsidyPurchaseEnabled eligiblePurchaseItems={items} purchasePreset={item} purchaseManagerContext={managerContext} triggerButton={<Button variant="outline">購入を記録</Button>} />
  </div>;
}
