"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { decideLinkedPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { PRE_APPROVAL_LINK_NOTICE, linkHasPreApprovalItem, purchaseExpectations } from "@/lib/subsidy-purchase";
import { SUBSIDY_STATUS_DISPLAY, isPreApprovalSubsidyStatus } from "@/lib/status-display";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription } from "@/components/ui/dialog";

export type LinkedDecisionProps = {
  transactionId: string; version: number; status: string; link: TransactionSubsidyLink;
  currentFinancialAccountId?: string | null;
  walletAccounts: { id: string; name: string; is_active: boolean | null }[]; walletLoadError?: boolean;
};
export function LinkedDecisionDialog({ transactionId, version, status, link, currentFinancialAccountId, walletAccounts, walletLoadError }: LinkedDecisionProps) {
  const router = useRouter();
  const [decision, setDecision] = useState<"approve" | "reject" | "refund" | null>(null);
  const [wallet, setWallet] = useState(currentFinancialAccountId ?? "");
  const [reason, setReason] = useState("");
  const [confirmations, setConfirmations] = useState<Record<string, boolean>>({});
  const [partial, setPartial] = useState<Record<string, boolean>>({});
  const [pending, setPending] = useState(false);
  const [snapshot, setSnapshot] = useState({ version, link });
  const expected = purchaseExpectations(decision ? snapshot.link : link);
  const activeWallets = walletAccounts.filter((a) => a.is_active === true);
  const submit = async (): Promise<void> => {
    if (!decision || !expected || pending) return;
    setPending(true);
    try {
      const result = await decideLinkedPurchase({ transaction_id: transactionId, expected_tx_version: snapshot.version,
        expected_items: expected, decision, financial_account_id: decision === "approve" ? wallet : null,
        reason: reason.trim() || null, receipt_confirmations: decision === "approve" ? snapshot.link.items.filter((i) => confirmations[i.id]).map((i) => ({ subsidy_item_id: i.id, partial_purchase_confirmed: partial[i.id] === true })) : [] });
      if ("error" in result) {
        toast.error(result.error);
        if (["subsidy_purchase_conflict", "subsidy_status_conflict"].includes(result.errorKey ?? "")) {
          setDecision(null); router.refresh(); window.dispatchEvent(new Event("ledger-refresh"));
        }
      } else {
        toast.success(decision === "approve" ? "承認しました" : decision === "reject" ? "却下しました" : "返金済みにしました");
        setDecision(null); router.refresh(); window.dispatchEvent(new Event("ledger-refresh"));
      }
    } catch { toast.error("購入操作に失敗しました。再読み込みしてください"); }
    finally { setPending(false); }
  };
  const open = (value: "approve" | "reject" | "refund"): void => {
    setSnapshot({ version, link });
    setReason(""); setConfirmations({}); setPartial({}); setWallet(currentFinancialAccountId ?? ""); setDecision(value);
  };
  return <>
    <div className="flex gap-1">
      {status === "pending" && <><Button size="sm" variant="outline" onClick={() => open("approve")}>承認する</Button><Button size="sm" variant="outline" onClick={() => open("reject")}>却下する</Button></>}
      {status === "approved" && <Button size="sm" variant="outline" onClick={() => open("refund")}>返金済みにする</Button>}
    </div>
    <Dialog open={!!decision} onOpenChange={(value) => { if (!value && !pending) setDecision(null); }}>
      <DialogContent>
        <DialogHeader><DialogTitle>{decision === "approve" ? "支援金の購入を承認" : decision === "reject" ? "支援金の購入を却下" : "返金済みにする"}</DialogTitle>
          <DialogDescription>経費申請と購入内訳を確認して実行してください。</DialogDescription></DialogHeader>
        {!expected && <p role="alert">購入情報を取得できません。再読み込みしてください</p>}
        {decision === "approve" && <>
          <label>財布<select aria-label="財布" value={wallet} onChange={(e) => setWallet(e.target.value)} className="block w-full border p-2" disabled={pending}>
            <option value="">財布を選択してください</option>{activeWallets.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
          </select></label>
          {(walletLoadError || !activeWallets.length) && <p role="alert">財布候補を取得できません。再読み込みしてください。</p>}
          <LinkedReceiptConfirmations link={snapshot.link} confirmations={confirmations} partial={partial} pending={pending} onConfirmationsChange={setConfirmations} onPartialChange={setPartial} />
        </>}
        {decision === "reject" && <label>却下理由（必須）<Input aria-label="却下理由（必須）" value={reason} onChange={(e) => setReason(e.target.value)} disabled={pending} /></label>}
        {decision === "refund" && <p>元の承認情報を保持して返金済みにします。</p>}
        <Button onClick={submit} disabled={pending || !expected || (decision === "reject" && !reason.trim()) || (decision === "approve" && (walletLoadError || !activeWallets.some((a) => a.id === wallet)))}>{pending ? "処理中..." : "実行する"}</Button>
      </DialogContent>
    </Dialog>
  </>;
}

/** Shared opt-in fields, also rendered by the mobile decision surface. */
export function LinkedReceiptConfirmations({ link, confirmations, partial, pending, onConfirmationsChange, onPartialChange }: {
  link: TransactionSubsidyLink; confirmations: Record<string, boolean>; partial: Record<string, boolean>; pending: boolean;
  onConfirmationsChange: (next: Record<string, boolean>) => void; onPartialChange: (next: Record<string, boolean>) => void;
}) {
  return <>{linkHasPreApprovalItem(link) && <p role="note" className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">{PRE_APPROVAL_LINK_NOTICE}</p>}
    {link.items.map((item) => <div key={item.id} className="space-y-2 border-t pt-2">
            <p>{item.name ?? "閲覧できない項目"}{item.status && isPreApprovalSubsidyStatus(item.status) ? `（${SUBSIDY_STATUS_DISPLAY[item.status as keyof typeof SUBSIDY_STATUS_DISPLAY].label}）` : ""} / 申請額 ¥{item.requested_amount?.toLocaleString() ?? "未取得"} / {item.confirmed_allocation_total !== undefined
              ? `承認後の確認済み配分合計 ¥${BigInt(item.confirmed_allocation_total).toLocaleString("ja-JP")}`
              : `この取引での配分額 ¥${item.allocated_amount?.toLocaleString() ?? "未取得"}`}</p>
            {item.status === "approved" && <>
              <label className="flex gap-2"><input type="checkbox" checked={confirmations[item.id] === true} disabled={pending} onChange={(e) => onConfirmationsChange({ ...confirmations, [item.id]: e.target.checked })} />領収書を確認済みにする（{item.name}）</label>
              {confirmations[item.id] && <div className="space-y-1"><label className="flex gap-2"><input type="checkbox" checked={partial[item.id] === true} disabled={pending} onChange={(e) => onPartialChange({ ...partial, [item.id]: e.target.checked })} />申請額より購入合計が少ない場合、一部購入であることを確認しました</label></div>}
            </>}
          </div>)}</>;
}
