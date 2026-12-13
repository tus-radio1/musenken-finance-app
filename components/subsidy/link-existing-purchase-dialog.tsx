"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { searchExistingSubsidyPurchases } from "@/app/(authenticated)/subsidies/purchase-search-actions";
import { linkExistingSubsidyPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { SubsidyAllocationFields } from "@/components/transaction/subsidy-allocation-fields";
import { isConfirmedPurchase, linkAllocations, purchaseExpectations, type PurchaseAllocation, type EligiblePurchaseItem } from "@/lib/subsidy-purchase";
import { StatusBadge } from "@/components/status-badge";
import { EXPENSE_SUBSIDY_NOTICE_MESSAGES } from "@/lib/expense-subsidy-items";
import { SUBSIDY_STATUS_DISPLAY, isPreApprovalSubsidyStatus } from "@/lib/status-display";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription, DialogTrigger } from "@/components/ui/dialog";

type Candidate = NonNullable<Awaited<ReturnType<typeof searchExistingSubsidyPurchases>>["data"]>[number];
export function LinkExistingPurchaseDialog({ item }: { item: EligiblePurchaseItem }) {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [search, setSearch] = useState("");
  const [candidates, setCandidates] = useState<Candidate[]>([]);
  const [selected, setSelected] = useState<Candidate | null>(null);
  const [allocations, setAllocations] = useState<PurchaseAllocation[]>([]);
  const [confirmed, setConfirmed] = useState(false);
  const [refundedAcknowledged, setRefundedAcknowledged] = useState(false);
  const [pending, setPending] = useState(false);
  const searchExpenses = async (): Promise<void> => {
    setPending(true);
    try {
      const result = await searchExistingSubsidyPurchases(item.accounting_group_id, search);
      if (result.error) toast.error(result.error); else setCandidates(result.data ?? []);
    } finally { setPending(false); }
  };
  const select = (tx: Candidate): void => {
    setSelected(tx); setConfirmed(false); setRefundedAcknowledged(false);
    const existing = tx.subsidy_link ? linkAllocations(tx.subsidy_link) : [];
    setAllocations(existing.some((a) => a.subsidy_item_id === item.id) ? existing : [...existing, { subsidy_item_id: item.id, allocated_amount: 0 }]);
  };
  const submit = async (): Promise<void> => {
    if (!selected || pending || (selected.approval_status === "refunded" && !refundedAcknowledged)) return;
    const existing = selected.subsidy_link ? purchaseExpectations(selected.subsidy_link) : [];
    if (!existing) { toast.error("購入情報を再読み込みしてください"); return; }
    const expected = existing.some((i) => i.id === item.id) ? existing : [...existing, { id: item.id, status: item.status, version: item.version }];
    setPending(true);
    try {
      const result = await linkExistingSubsidyPurchase({ transaction_id: selected.id, expected_tx_version: selected.version, allocations, expected_items: expected });
      if ("error" in result) {
        toast.error(result.error);
        if (["subsidy_purchase_conflict", "subsidy_status_conflict"].includes(result.errorKey ?? "")) { setOpen(false); router.refresh(); }
      } else { toast.success("既存の経費申請を紐付けました"); setOpen(false); router.refresh(); }
    } finally { setPending(false); }
  };
  return <Dialog open={open} onOpenChange={(value) => { if (!pending) { setOpen(value); setSelected(null); setCandidates([]); } }}>
    <DialogTrigger asChild><Button variant="outline">既存の経費申請を紐付け（{item.name}）</Button></DialogTrigger>
    <DialogContent className="max-h-[90vh] overflow-y-auto"><DialogHeader><DialogTitle>既存の経費申請を紐付け</DialogTitle><DialogDescription>同じ会計グループの領収書付き経費を検索します。</DialogDescription></DialogHeader>
      <p className="text-sm">{item.name}（{SUBSIDY_STATUS_DISPLAY[item.status].label}）</p>
      {isPreApprovalSubsidyStatus(item.status) && <p role="note" className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">{EXPENSE_SUBSIDY_NOTICE_MESSAGES.pre_approval}</p>}
      <label>概要で検索<Input value={search} onChange={(e) => setSearch(e.target.value)} /></label><Button onClick={searchExpenses} disabled={pending}>検索する</Button>
      <div className="space-y-2">{candidates.map((tx) => <div key={tx.id} className="rounded border p-2 text-sm">
        <p>{tx.date} / {tx.profiles?.name ?? "未登録"} / {tx.description} / ¥{Math.abs(tx.amount).toLocaleString()} / <StatusBadge status={tx.approval_status} /></p>
        {!tx.fiscal_years?.is_current && <p>過去年度の変更には管理者権限が必要です</p>}
        {tx.receipt_view_url && <a href={tx.receipt_view_url} target="_blank" rel="noreferrer">領収書を確認</a>}
        <Button variant="outline" size="sm" disabled={pending} onClick={() => select(tx)}>この経費を選択</Button>
      </div>)}</div>
      {selected && <>
        <p>{selected.description}</p>
        <SubsidyAllocationFields items={[item, ...(selected.subsidy_link?.items.filter((i) => i.id !== item.id).map((i) => ({ id: i.id, name: i.name ?? "閲覧できない項目", status: i.status ?? "approved", version: i.version ?? 0, requested_amount: i.requested_amount ?? 0, approved_amount: null, accounting_group_id: item.accounting_group_id })) ?? [])]} allocations={allocations} onChange={setAllocations} receiptAmount={Math.abs(selected.amount)} allowAdd={false} />
        {isConfirmedPurchase(selected) && selected.approval_status !== "refunded" && <label className="flex gap-2"><input type="checkbox" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} />取引の承認は保持されます。領収書と内訳を確認しました</label>}
        {selected.approval_status === "refunded" && <div role="alert" className="space-y-2 rounded border border-warning/50 bg-warning p-3 text-sm">
          <p>返金済みの経費は、紐付け後に配分の変更・紐付け解除・削除ができません。修正手順はまだ用意されていません。</p>
          <label className="flex gap-2"><input type="checkbox" checked={refundedAcknowledged} onChange={(e) => setRefundedAcknowledged(e.target.checked)} />この制約を理解し、この経費を紐付けることを確認しました</label>
        </div>}
        <Button disabled={pending || (isConfirmedPurchase(selected) && selected.approval_status !== "refunded" && !confirmed) || (selected.approval_status === "refunded" && !refundedAcknowledged)} onClick={submit}>紐付ける</Button>
      </>}
    </DialogContent>
  </Dialog>;
}
