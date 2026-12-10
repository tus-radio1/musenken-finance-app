"use client";

/**
 * 取引の承認/却下ボタン。
 *
 * 承認フロー許可遷移:
 *   pending → approved  (管理者・会計。過年度は管理者のみ)
 *   pending → rejected  (同上)
 * 制約: 自分の申請は誰も承認できない (isMyTransaction で制御)。
 * サーバー側の権限チェックは app/actions.ts の updateTransactionStatus が二重に行う
 * （判定は lib/roles/permissions.ts の checkTransactionApproval）。
 */

import { useState } from "react";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui/button";
import { Check, X, Loader2 } from "lucide-react";
import { updateTransactionStatus } from "@/app/actions";
import { toast } from "sonner";
import {
  Tooltip,
  TooltipContent,
  TooltipProvider,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { StatusBadge } from "@/components/status-badge";
import { RejectDialog } from "@/components/reject-dialog";
import { isStaleDecisionError } from "@/lib/transaction-errors";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

import { LinkedDecisionDialog } from "@/components/transaction/linked-decision-dialog";
import { CorrectAllocationDialog } from "@/components/subsidy/correct-allocation-dialog";
import type { TransactionSubsidyLink } from "@/lib/ledger";

type Props = {
  transactionVersion?: number;
  subsidyLink?: TransactionSubsidyLink | null;
  canDecideLinked?: boolean;
  /** Admin correction of a refunded linked purchase (PR6). */
  canCorrectLinked?: boolean;
  transactionId: string;
  status: string;
  canApprove: boolean;
  isMyTransaction: boolean;
  /** 将来の承認条件分岐用（金額閾値による承認フロー等） */
  amount?: number;
  currentFinancialAccountId?: string | null;
  currentFinancialAccountName?: string | null;
  walletAccounts?: Array<{ id: string; name: string; is_active: boolean | null }>;
  walletLoadError?: boolean;
};

export function ApprovalActions({
  transactionId,
  transactionVersion, subsidyLink, canDecideLinked, canCorrectLinked,
  status,
  canApprove,
  isMyTransaction,
  amount,
  currentFinancialAccountId,
  currentFinancialAccountName,
  walletAccounts = [],
  walletLoadError = false,
}: Props) {
  const router = useRouter();
  const [loading, setLoading] = useState(false);
  const [confirmationStatus, setConfirmationStatus] = useState<"approved" | "rejected" | null>(null);
  const [approvalOpen, setApprovalOpen] = useState(false);
  const [selectedWalletId, setSelectedWalletId] = useState("");
  const activeWallets = walletAccounts.filter((wallet) => wallet.is_active === true);
  const currentWalletActive = activeWallets.some((wallet) => wallet.id === currentFinancialAccountId);
  const selectedWalletActive = activeWallets.some((wallet) => wallet.id === selectedWalletId);

  // 資金移動の行は台帳側で「処理済」バッジを出し、この承認操作は使わない。
  // 却下は理由が必須（lib/rejected-reason.ts）。RejectDialog が検証済みの理由を渡す。
  const reject = async (reason: string) => {
    setLoading(true);
    try {
      const res = await updateTransactionStatus(transactionId, "rejected", reason);
      if ("error" in res) {
        toast.error(res.error);
        // The row was decided or edited elsewhere: let the lists drop it.
        if (isStaleDecisionError(res.error)) window.dispatchEvent(new Event("ledger-refresh"));
      } else {
        toast.success("却下しました");
        window.dispatchEvent(new Event("ledger-refresh"));
        setConfirmationStatus(null);
      }
    } catch {
      toast.error("処理に失敗しました");
    } finally {
      setLoading(false);
    }
  };

  const openApprovalDialog = () => {
    setSelectedWalletId(currentFinancialAccountId ?? "");
    setApprovalOpen(true);
  };

  const approve = async () => {
    if (loading || walletLoadError || !selectedWalletActive) return;
    setLoading(true);
    try {
      const result = await updateTransactionStatus(
        transactionId,
        "approved",
        undefined,
        selectedWalletId,
      );
      if ("error" in result) {
        toast.error(result.error);
        if (isStaleDecisionError(result.error)) window.dispatchEvent(new Event("ledger-refresh"));
      } else {
        toast.success("承認しました");
        setApprovalOpen(false);
        window.dispatchEvent(new Event("ledger-refresh"));
      }
    } catch {
      toast.error("処理に失敗しました");
    } finally {
      setLoading(false);
    }
  };

  // Grants are confirmed or cancelled only through the grant operations (PR7).
  if (subsidyLink?.role === "grant") {
    return <div className="flex flex-wrap items-center gap-1">
      <StatusBadge status={status} />
      <span className="text-xs text-muted-foreground">支援課入金は支援金管理で確認・取消します</span>
    </div>;
  }

  if (subsidyLink?.role === "purchase") {
    if (status === "refunded" && canCorrectLinked && transactionVersion && amount !== undefined) {
      return <div className="flex flex-wrap items-center gap-1">
        <StatusBadge status={status} />
        <CorrectAllocationDialog transactionId={transactionId} version={transactionVersion} receiptAmount={Math.abs(amount)} link={subsidyLink} />
      </div>;
    }
    if (isMyTransaction || !canDecideLinked || !transactionVersion || !["pending", "approved"].includes(status)) return <StatusBadge status={status} />;
    return <LinkedDecisionDialog transactionId={transactionId} version={transactionVersion} status={status} link={subsidyLink} currentFinancialAccountId={currentFinancialAccountId} walletAccounts={walletAccounts} walletLoadError={walletLoadError} />;
  }

  if (status !== "pending" || !canApprove || isMyTransaction) {
    return <StatusBadge status={status} />;
  }

  return (
    <div className="flex items-center gap-1">
      <TooltipProvider>
        <Tooltip>
          <TooltipTrigger asChild>
            <Button
              size="icon"
              variant="outline"
              className="h-11 w-11 text-success-foreground hover:bg-success hover:text-success-foreground"
              aria-label="承認する"
              onClick={openApprovalDialog}
              disabled={loading}
            >
              {loading ? (
                <Loader2 className="h-3 w-3 animate-spin" aria-hidden="true" />
              ) : (
                <Check className="h-4 w-4" aria-hidden="true" />
              )}
            </Button>
          </TooltipTrigger>
          <TooltipContent>
            <p>承認する</p>
          </TooltipContent>
        </Tooltip>
      </TooltipProvider>

      <TooltipProvider>
        <Tooltip>
          <TooltipTrigger asChild>
            <Button
              size="icon"
              variant="outline"
              className="h-11 w-11 text-destructive hover:text-destructive hover:bg-destructive/10"
              aria-label="却下する"
              onClick={() => setConfirmationStatus("rejected")}
              disabled={loading}
            >
              <X className="h-4 w-4" aria-hidden="true" />
            </Button>
          </TooltipTrigger>
          <TooltipContent>
            <p>却下する</p>
          </TooltipContent>
        </Tooltip>
      </TooltipProvider>
      <RejectDialog
        open={confirmationStatus === "rejected"}
        onOpenChange={(open) => !open && setConfirmationStatus(null)}
        pending={loading}
        onConfirm={reject}
      />
      <AlertDialog open={approvalOpen} onOpenChange={(open) => !loading && setApprovalOpen(open)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>申請を承認しますか？</AlertDialogTitle>
            <AlertDialogDescription>承認する財布を確認してください。</AlertDialogDescription>
          </AlertDialogHeader>
          {walletLoadError || activeWallets.length === 0 ? (
            <div role="alert" className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">
              財布候補を取得できません。再読み込みしてください。
              <Button type="button" variant="ghost" size="sm" onClick={() => router.refresh()}>
                再読み込み
              </Button>
            </div>
          ) : (
            <div className="space-y-2">
              <label htmlFor={`approval-wallet-${transactionId}`} className="text-sm font-medium">財布</label>
              <Select value={selectedWalletId} onValueChange={setSelectedWalletId}>
                <SelectTrigger id={`approval-wallet-${transactionId}`}>
                  <SelectValue placeholder="財布を選択してください" />
                </SelectTrigger>
                <SelectContent>
                  {currentFinancialAccountId && !currentWalletActive && (
                    <SelectItem value={currentFinancialAccountId} disabled>
                      {currentFinancialAccountName ?? "現在の財布"}（無効）
                    </SelectItem>
                  )}
                  {activeWallets.map((wallet) => (
                    <SelectItem key={wallet.id} value={wallet.id}>{wallet.name}</SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          )}
          <AlertDialogFooter>
            <AlertDialogCancel disabled={loading}>キャンセル</AlertDialogCancel>
            <Button type="button" onClick={approve} disabled={loading || walletLoadError || !selectedWalletActive}>
              {loading ? <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" /> : null}
              承認する
            </Button>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}
