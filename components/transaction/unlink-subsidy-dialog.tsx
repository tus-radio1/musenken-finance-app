"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { unlinkSubsidyPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { formatCurrency } from "@/lib/format";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import { isConfirmedPurchase, purchaseExpectations } from "@/lib/subsidy-purchase";

/** The expense changed or the links are already gone: close and reload instead of retrying. */
const RELOAD_KEYS = ["subsidy_purchase_conflict", "subsidy_status_conflict", "subsidy_purchase_not_found", "subsidy_item_not_found"];

type Props = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  /** A snapshot taken when the menu item was chosen; its version and item versions are the expectations sent. */
  transaction: {
    id: string; version?: number; approval_status: string | null; approved_by?: string | null; approved_at?: string | null;
    subsidy_link?: TransactionSubsidyLink | null;
  };
};

/**
 * Confirms 「支援金の紐付けをすべて外す」 (issue #215 B2). The 経費申請 stays as an ordinary expense
 * paid from the club fee. An approved expense (会計 / admin only) additionally needs a reason and an
 * explicit confirmation, because its approval is kept. The RPC re-checks every rule.
 */
export function UnlinkSubsidyDialog({ open, onOpenChange, transaction }: Props) {
  const router = useRouter();
  const [reason, setReason] = useState("");
  const [confirmed, setConfirmed] = useState(false);
  const [pending, setPending] = useState(false);
  const link = transaction.subsidy_link?.role === "purchase" ? transaction.subsidy_link : null;
  const expected = link ? purchaseExpectations(link) : null;
  // Any confirmed expense (approved, or legacy accepted with an approver) keeps its approval: reason + confirmation.
  const approved = transaction.approval_status !== "pending" && isConfirmedPurchase(transaction);
  const ready = !!link && !!expected && !!transaction.version && (!approved || (reason.trim() !== "" && confirmed));

  const close = (): void => {
    onOpenChange(false);
    setReason("");
    setConfirmed(false);
  };
  const submit = async (): Promise<void> => {
    if (!ready || !expected || pending) return;
    setPending(true);
    try {
      const result = await unlinkSubsidyPurchase({
        transaction_id: transaction.id,
        expected_tx_version: transaction.version ?? 0,
        expected_items: expected,
        reason: reason.trim() || null,
      });
      if ("error" in result) {
        toast.error(result.error);
        if (RELOAD_KEYS.includes(result.errorKey ?? "")) { close(); router.refresh(); window.dispatchEvent(new Event("ledger-refresh")); }
        return;
      }
      toast.success("支援金の紐付けを外しました");
      close();
      router.refresh();
      window.dispatchEvent(new Event("ledger-refresh"));
    } catch {
      toast.error("購入操作に失敗しました。再読み込みしてください");
    } finally { setPending(false); }
  };

  return <Dialog open={open} onOpenChange={(value) => { if (!pending) { if (value) onOpenChange(true); else close(); } }}>
    <DialogContent className={DIALOG_WIDTH_CLASS.confirm}>
      <DialogHeader>
        <DialogTitle>支援金の紐付けをすべて外しますか</DialogTitle>
        <DialogDescription>
          この経費申請から、次の支援金品目への紐付けをすべて外します。経費申請は通常の経費（部費で負担）として残ります。
        </DialogDescription>
      </DialogHeader>
      {link && <ul className="space-y-1 text-sm" aria-label="外す紐付け">
        {link.items.map((item) => <li key={item.id} className="flex justify-between gap-2">
          <span className="min-w-0 break-words">{item.name ?? "（名称なし）"}</span>
          {item.allocated_amount != null && <span className="shrink-0 tabular-nums">{formatCurrency(item.allocated_amount)}</span>}
        </li>)}
      </ul>}
      {(!link || !expected || !transaction.version) &&
        <p role="alert" className="text-sm text-destructive">購入情報を再読み込みしてください</p>}
      {approved && <div className="space-y-3">
        <p className="text-sm text-muted-foreground">この経費申請はすでに承認されています。承認はそのまま保持され、金額・出納帳・予算・財布の残高は変わりません。</p>
        <label className="block space-y-1 text-sm">
          <span>理由（必須）</span>
          <Input aria-label="理由" value={reason} maxLength={1000} onChange={(e) => setReason(e.target.value)} />
        </label>
        <label className="flex items-start gap-2 text-sm">
          <Checkbox className="mt-0.5" checked={confirmed} onCheckedChange={(value) => setConfirmed(value === true)} aria-label="承認された経費申請から紐付けを外すことを確認しました" />
          <span>承認された経費申請から紐付けを外すことを確認しました</span>
        </label>
      </div>}
      <DialogFooter>
        <Button type="button" variant="outline" onClick={close} disabled={pending}>キャンセル</Button>
        <Button type="button" variant="destructive" onClick={() => void submit()} disabled={!ready || pending}>{pending ? "処理中..." : "紐付けを外す"}</Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>;
}
