"use client";

import { useRouter } from "next/navigation";
import { Input } from "@/components/ui/input";
import { deleteLinkedPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { purchaseExpectations, isConfirmedPurchase, purchaseErrorMessage, unlinkItemBlockReason } from "@/lib/subsidy-purchase";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import { useState } from "react";
import { Link2, MoreHorizontal, Pencil, Trash2, Unlink } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { deleteTransaction } from "@/app/actions";
import { toast } from "sonner";
import { TransactionForm } from "@/components/transaction-form";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { LinkOwnExpenseDialog } from "@/components/transaction/link-own-expense-dialog";
import { UnlinkSubsidyDialog } from "@/components/transaction/unlink-subsidy-dialog";
import { LINK_OWN_EXPENSE_RECEIPT_REQUIRED_MESSAGE, type ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";

type LedgerTransaction = {
  version?: number;
  approved_at?: string | null;
  subsidy_link?: TransactionSubsidyLink | null;
  id: string;
  date: string | null;
  created_by: string | null;
  created_by_name?: string | null;
  description: string | null;
  amount: number;
  receipt_public_url?: string | null;
  approval_status: string | null;
  approved_by_name?: string | null;
  rejected_reason?: string | null;
  remarks?: string | null;
  accounting_group_id?: string | null;
  financial_account_id?: string | null;
  financial_account_name?: string | null;
  financial_account_is_active?: boolean | null;
  receipt_url?: string | null;
  approved_by?: string | null;
  is_subsidy?: boolean;
  subsidy_id?: string;
};

type Category = {
  id: string;
  name: string;
};

type Props = {
  transaction: LedgerTransaction;
  categories: Category[];
  canEdit: boolean;
  canDelete: boolean;
  /** Whether the edit form shows the approval status field. */
  canChangeApprovalStatus?: boolean;
  userRole?: "admin" | "accounting" | "general" | null;
  users?: { id: string; name: string }[];
  accountingUserId?: string;
  financialAccounts?: { id: string; name: string; is_active?: boolean | null }[];
  defaultFinancialAccountId?: string;
  canSelectFinancialAccount?: boolean;
  financialAccountLoadError?: boolean;
  /** Offer 「支援金品目に紐付け」 for the actor's own pending expense (issue #215). */
  linkSubsidy?: { items: ExpenseSubsidyItem[]; groups: Category[]; itemsLoadError?: boolean };
  /** Offer 「支援金の紐付けを外す」 on a linked purchase (issue #215 B2); the caller decides with canUnlinkSubsidyPurchase. */
  canUnlink?: boolean;
};

export function TransactionRowActions({
  transaction,
  categories,
  canEdit,
  canDelete,
  canChangeApprovalStatus = false,
  userRole,
  users,
  accountingUserId,
  financialAccounts,
  defaultFinancialAccountId,
  canSelectFinancialAccount = false,
  financialAccountLoadError = false,
  linkSubsidy,
  canUnlink = false,
}: Props) {
  const router = useRouter();
  const linked = transaction.subsidy_link?.role === "purchase" ? transaction.subsidy_link : null;
  const refunded = !!linked && transaction.approval_status === "refunded";
  const [reason, setReason] = useState("");
  const [deleting, setDeleting] = useState(false);
  const [isEditOpen, setIsEditOpen] = useState(false);
  const [isLinkOpen, setIsLinkOpen] = useState(false);
  const [unlinkTarget, setUnlinkTarget] = useState<LedgerTransaction | null>(null);
  const [showDeleteDialog, setShowDeleteDialog] = useState(false);
  const [deleteTarget, setDeleteTarget] = useState(transaction);

  const handleDelete = async () => {
    if (deleting) return;
    if (refunded) { toast.error(purchaseErrorMessage("subsidy_transition_consult_required")); return; }
    const targetLink = deleteTarget.subsidy_link?.role === "purchase" ? deleteTarget.subsidy_link : null;
    const expected = targetLink ? purchaseExpectations(targetLink) : null;
    if (targetLink && (!expected || !deleteTarget.version)) { toast.error("購入情報を再読み込みしてください"); return; }
    setDeleting(true);
    const res = targetLink ? await deleteLinkedPurchase({ transaction_id: deleteTarget.id, expected_tx_version: deleteTarget.version ?? 0, expected_items: expected!, reason: reason.trim() || null }) : await deleteTransaction(transaction.id);
    setDeleting(false);
    if ("error" in res) {
      toast.error(res.error);
      if ("errorKey" in res && ["subsidy_purchase_conflict", "subsidy_status_conflict"].includes(String(res.errorKey))) { setShowDeleteDialog(false); router.refresh(); window.dispatchEvent(new Event("ledger-refresh")); }
    } else {
      setShowDeleteDialog(false);
      router.refresh();
      toast.success("削除しました");
      window.dispatchEvent(new Event("ledger-refresh"));
    }
  };

  if (refunded) return <span className="text-xs text-muted-foreground">{purchaseErrorMessage("subsidy_transition_consult_required")}</span>;
  if (!canEdit && !canDelete && !linkSubsidy && !canUnlink) return null;
  const hasReceipt = !!transaction.receipt_url;
  const unlinkBlocked = canUnlink && linked ? unlinkItemBlockReason(linked) : null;
  return (
    <>
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <Button variant="ghost" className="h-8 w-8 p-0">
            <span className="sr-only">メニューを開く</span>
            <MoreHorizontal className="h-4 w-4" aria-hidden="true" />
          </Button>
        </DropdownMenuTrigger>
        <DropdownMenuContent align="end">
          {canEdit && (
            <DropdownMenuItem onClick={() => setIsEditOpen(true)}>
              <Pencil className="mr-2 h-4 w-4" aria-hidden="true" />
              編集
            </DropdownMenuItem>
          )}
          {linkSubsidy && (
            <DropdownMenuItem disabled={!hasReceipt} onClick={() => setIsLinkOpen(true)}>
              <Link2 className="mr-2 h-4 w-4" aria-hidden="true" />
              <span>
                支援金品目に紐付け
                {!hasReceipt && <span className="block text-xs text-muted-foreground">{LINK_OWN_EXPENSE_RECEIPT_REQUIRED_MESSAGE}</span>}
              </span>
            </DropdownMenuItem>
          )}
          {canUnlink && (
            <DropdownMenuItem disabled={!!unlinkBlocked} onClick={() => setUnlinkTarget(transaction)}>
              <Unlink className="mr-2 h-4 w-4" aria-hidden="true" />
              <span>
                支援金の紐付けを外す
                {unlinkBlocked && <span className="block text-xs text-muted-foreground">{unlinkBlocked}</span>}
              </span>
            </DropdownMenuItem>
          )}
          {canDelete && (
            <DropdownMenuItem
              onSelect={(e) => {
                e.preventDefault();
                setDeleteTarget(transaction);
                setShowDeleteDialog(true);
              }}
              className="text-destructive focus:text-destructive"
            >
              <Trash2 className="mr-2 h-4 w-4" aria-hidden="true" />
              削除
            </DropdownMenuItem>
          )}
        </DropdownMenuContent>
      </DropdownMenu>

      <AlertDialog open={showDeleteDialog} onOpenChange={setShowDeleteDialog}>
        <AlertDialogContent className={DIALOG_WIDTH_CLASS.confirm}>
          <AlertDialogHeader>
            <AlertDialogTitle>レコードの削除</AlertDialogTitle>
            <AlertDialogDescription>
              このレコードを削除しますか？この操作は元に戻せません。
            </AlertDialogDescription>
          </AlertDialogHeader>
          {linked && isConfirmedPurchase(deleteTarget) && <label>承認された購入を削除します。変更理由（必須）<Input aria-label="削除理由" value={reason} onChange={(e) => setReason(e.target.value)} /></label>}
          <AlertDialogFooter>
            <AlertDialogCancel>キャンセル</AlertDialogCancel>
            <Button variant="destructive" disabled={deleting || (!!linked && isConfirmedPurchase(deleteTarget) && !reason.trim())} onClick={handleDelete}>
              削除
            </Button>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>

      {canUnlink && (
        <UnlinkSubsidyDialog
          open={unlinkTarget !== null}
          onOpenChange={(open) => { if (!open) setUnlinkTarget(null); }}
          transaction={unlinkTarget ?? transaction}
        />
      )}

      {linkSubsidy && (
        <LinkOwnExpenseDialog
          open={isLinkOpen}
          onOpenChange={setIsLinkOpen}
          transaction={transaction}
          items={linkSubsidy.items}
          groups={linkSubsidy.groups}
          itemsLoadError={linkSubsidy.itemsLoadError}
        />
      )}

      {canEdit && (
        <TransactionForm
          categories={categories}
          initialData={transaction}
          open={isEditOpen}
          onOpenChange={setIsEditOpen}
          triggerButton={<span className="hidden" />}
          userRole={userRole}
          users={users}
          accountingUserId={accountingUserId}
          financialAccounts={financialAccounts}
          defaultFinancialAccountId={defaultFinancialAccountId}
          canSelectFinancialAccount={canSelectFinancialAccount}
          financialAccountLoadError={financialAccountLoadError}
          canChangeApprovalStatus={canChangeApprovalStatus}
        />
      )}
    </>
  );
}
