"use client";

import { Plus } from "lucide-react";
import { TransactionForm } from "@/components/transaction-form";
import { useState } from "react";

type Props = {
  categories: { id: string; name: string }[];
  financialAccounts?: { id: string; name: string; type: string; is_active: boolean | null; display_order: number | null }[];
  defaultFinancialAccountId?: string;
  canSelectFinancialAccount?: boolean;
  financialAccountLoadError?: boolean;
};

export function MobileNewTransactionFab({
  categories,
  financialAccounts,
  defaultFinancialAccountId,
  canSelectFinancialAccount,
  financialAccountLoadError,
}: Props) {
  const [open, setOpen] = useState(false);

  return (
    <div className="fixed bottom-20 right-5 md:bottom-5 md:hidden z-40">
      <TransactionForm
        categories={categories}
        financialAccounts={financialAccounts}
        defaultFinancialAccountId={defaultFinancialAccountId}
        canSelectFinancialAccount={canSelectFinancialAccount}
        financialAccountLoadError={financialAccountLoadError}
        open={open}
        onOpenChange={setOpen}
        triggerButton={
          <button aria-label="新規申請" className="h-14 w-14 rounded-full bg-primary text-primary-foreground shadow-lg flex items-center justify-center text-3xl">
            <Plus className="h-6 w-6" aria-hidden="true" />
          </button>
        }
      />
    </div>
  );
}
