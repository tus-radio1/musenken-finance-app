"use client";

/**
 * 資金移動の行メニュー（編集 / 削除）。
 * 資金移動は2件（移動元・移動先）で1つの取引なので、どちらの行から操作しても
 * 両方をまとめて編集・削除する（update_transfer / delete_transfer）。
 */

import { useState } from "react";
import { useRouter } from "next/navigation";
import { MoreHorizontal, Pencil, Trash2 } from "lucide-react";
import { toast } from "sonner";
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
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { TransferForm } from "@/components/transfer-form";
import { deleteTransfer } from "@/app/(authenticated)/ledger/actions";
import type { TransferPair } from "@/lib/transfer-pairs";

type WalletAccount = { id: string; name: string; is_active: boolean | null };

type Props = {
  pair: TransferPair;
  canEdit: boolean;
  canDelete: boolean;
  /** Every wallet the viewer can read, with its active flag. */
  walletAccounts: WalletAccount[];
};

/**
 * Wallets the edit form offers: the active ones, plus the two wallets the
 * transfer already uses (an inactive current wallet stays visible but cannot
 * be newly chosen elsewhere).
 */
function buildWalletOptions(
  walletAccounts: WalletAccount[],
  pair: TransferPair,
): Array<{ id: string; name: string }> {
  const current = [pair.from, pair.to].flatMap((leg) =>
    leg.financial_account_id
      ? [{ id: leg.financial_account_id, name: leg.financial_account_name ?? "不明な財布" }]
      : [],
  );
  const options = new Map<string, { id: string; name: string }>();
  for (const wallet of walletAccounts) {
    if (wallet.is_active === true) options.set(wallet.id, { id: wallet.id, name: wallet.name });
  }
  for (const wallet of current) {
    if (!options.has(wallet.id)) {
      const known = walletAccounts.find((w) => w.id === wallet.id);
      options.set(wallet.id, { id: wallet.id, name: known?.name ?? wallet.name });
    }
  }
  return [...options.values()];
}

export function TransferRowActions({ pair, canEdit, canDelete, walletAccounts }: Props) {
  const router = useRouter();
  const [isEditOpen, setIsEditOpen] = useState(false);
  const [showDeleteDialog, setShowDeleteDialog] = useState(false);
  const [deleting, setDeleting] = useState(false);

  if (!canEdit && !canDelete) return null;

  const { from, to } = pair;
  const transferId = from.transfer_id ?? "";
  const expectedFromVersion = from.version ?? 0;
  const expectedToVersion = to.version ?? 0;

  const handleDelete = async () => {
    if (deleting) return;
    setDeleting(true);
    const res = await deleteTransfer({ transferId, expectedFromVersion, expectedToVersion });
    setDeleting(false);
    if ("error" in res) {
      toast.error(res.error);
      if (
        "errorKey" in res
        && (res.errorKey === "transfer_conflict" || res.errorKey === "transfer_not_found")
      ) {
        setShowDeleteDialog(false);
        router.refresh();
        window.dispatchEvent(new Event("ledger-refresh"));
      }
      return;
    }
    setShowDeleteDialog(false);
    router.refresh();
    toast.success("資金移動を削除しました");
    window.dispatchEvent(new Event("ledger-refresh"));
  };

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
          {canDelete && (
            <DropdownMenuItem
              onSelect={(e) => {
                e.preventDefault();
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
            <AlertDialogTitle>資金移動の削除</AlertDialogTitle>
            <AlertDialogDescription>
              移動元・移動先の2件をまとめて削除します。この操作は元に戻せません。
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>キャンセル</AlertDialogCancel>
            <Button variant="destructive" disabled={deleting} onClick={handleDelete}>
              削除
            </Button>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>

      {canEdit && (
        <TransferForm
          mode="edit"
          open={isEditOpen}
          onOpenChange={setIsEditOpen}
          financialAccounts={buildWalletOptions(walletAccounts, pair)}
          initialData={{
            transferId,
            expectedFromVersion,
            expectedToVersion,
            date: from.date ?? "",
            amount: Math.abs(Number(from.amount)),
            fromAccountId: from.financial_account_id ?? "",
            toAccountId: to.financial_account_id ?? "",
            description: from.description ?? "",
            remarks: from.remarks ?? null,
          }}
        />
      )}
    </>
  );
}
