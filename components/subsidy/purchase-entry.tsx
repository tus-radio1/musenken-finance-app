"use client";

import { TransactionForm } from "@/components/transaction-form";
import { Button } from "@/components/ui/button";
import type { EligiblePurchaseItem } from "@/lib/subsidy-purchase";

export function SubsidyPurchaseEntry({ item, items, groups, managerContext = false }: {
  item: EligiblePurchaseItem; items: EligiblePurchaseItem[]; groups: { id: string; name: string }[];
  managerContext?: boolean;
}) {
  return <div className="flex items-center justify-between gap-3 rounded border p-3">
    <span>{item.name}</span>
    <TransactionForm categories={groups} subsidyPurchaseEnabled eligiblePurchaseItems={items} purchasePreset={item} purchaseManagerContext={managerContext} triggerButton={<Button variant="outline">購入を記録</Button>} />
  </div>;
}
