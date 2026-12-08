"use client";

/**
 * 返金済みの支援金購入の紐付け訂正 (PR6, 管理者のみ)。
 * 訂正後の内訳をまとめて指定し、確認 (dry-run) の結果を見てから実行する。
 * 入力を変えると確認結果は無効になる。
 */

import { useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { correctLinkedPurchaseAllocation } from "@/app/(authenticated)/subsidies/purchase-actions";
import { fetchCorrectionCandidates } from "@/app/(authenticated)/subsidies/correction-actions";
import {
  allocationTotal,
  correctionItemWarningMessage,
  linkAllocations,
  type CorrectionResult,
  type EligiblePurchaseItem,
  type ExpectedPurchaseItem,
  type PurchaseAllocation,
} from "@/lib/subsidy-purchase";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import { formatCurrency } from "@/lib/format";
import { getStatusDisplay } from "@/lib/status-display";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";

type Props = {
  transactionId: string;
  version: number;
  /** Absolute receipt total of the purchase. */
  receiptAmount: number;
  link: TransactionSubsidyLink;
  description?: string | null;
};

type Row = { itemId: string; name: string; amount: string; base: PurchaseAllocation | null };
type Candidates = { addEnabled: boolean; items: EligiblePurchaseItem[] };

const CONFLICT_KEYS = ["subsidy_purchase_conflict", "subsidy_status_conflict"];
const MAX_YEN = 2_147_483_647;

function parseYen(value: string): number | null {
  if (value.trim() === "") return null;
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed >= 1 && parsed <= MAX_YEN ? parsed : null;
}

function initialRows(link: TransactionSubsidyLink): Row[] {
  const allocations = linkAllocations(link);
  return link.items.map((item, index) => ({
    itemId: item.id,
    name: item.name ?? "閲覧できない項目",
    amount: String(allocations[index]?.allocated_amount ?? ""),
    base: allocations[index] ?? null,
  }));
}

/** Kept rows keep their recorded details; only the amount may change. */
function buildAllocations(rows: Row[]): PurchaseAllocation[] | null {
  const result: PurchaseAllocation[] = [];
  for (const row of rows) {
    const amount = parseYen(row.amount);
    if (amount === null) return null;
    result.push(row.base ? { ...row.base, allocated_amount: amount } : { subsidy_item_id: row.itemId, allocated_amount: amount });
  }
  return result;
}

function buildExpected(link: TransactionSubsidyLink, rows: Row[], candidates: EligiblePurchaseItem[]): ExpectedPurchaseItem[] | null {
  const expected = new Map<string, ExpectedPurchaseItem>();
  for (const item of link.items) {
    if (item.version === undefined || !item.status) return null;
    expected.set(item.id, { id: item.id, status: item.status as ExpectedPurchaseItem["status"], version: item.version });
  }
  for (const row of rows) {
    if (expected.has(row.itemId)) continue;
    const candidate = candidates.find((item) => item.id === row.itemId);
    if (!candidate) return null;
    expected.set(candidate.id, { id: candidate.id, status: candidate.status, version: candidate.version });
  }
  return [...expected.values()];
}

export function CorrectAllocationDialog({ transactionId, version, receiptAmount, link, description }: Props) {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [snapshot, setSnapshot] = useState({ version, link });
  const [rows, setRows] = useState<Row[]>([]);
  const [candidates, setCandidates] = useState<Candidates | null>(null);
  const [candidateError, setCandidateError] = useState<string | null>(null);
  const [addItemId, setAddItemId] = useState("");
  const [reason, setReason] = useState("");
  const [preview, setPreview] = useState<{ key: string; result: CorrectionResult } | null>(null);
  const [confirmed, setConfirmed] = useState(false);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const generation = useRef(0);

  const allocations = buildAllocations(rows);
  const expected = buildExpected(snapshot.link, rows, candidates?.items ?? []);
  const trimmedReason = reason.trim();
  const inputKey = JSON.stringify({ allocations, expected, reason: trimmedReason, version: snapshot.version });
  const currentPreview = preview?.key === inputKey ? preview.result : null;
  const total = allocations ? allocationTotal(allocations) : null;
  const overAllocated = total !== null && total > receiptAmount;
  const canPreview = !pending && !!allocations && !!expected && !!trimmedReason && !overAllocated;
  const canExecute = canPreview && !!currentPreview && !currentPreview.noop && confirmed;
  const names = new Map<string, string>([
    ...snapshot.link.items.map((item) => [item.id, item.name ?? "閲覧できない項目"] as const),
    ...(candidates?.items ?? []).map((item) => [item.id, item.name] as const),
  ]);
  const addable = (candidates?.items ?? []).filter((item) => !rows.some((row) => row.itemId === item.id));

  const invalidate = () => {
    generation.current += 1;
    setPreview(null);
    setConfirmed(false);
    setError(null);
  };

  const start = () => {
    setSnapshot({ version, link });
    setRows(initialRows(link));
    setReason("");
    setAddItemId("");
    setCandidates(null);
    setCandidateError(null);
    invalidate();
    setOpen(true);
    void fetchCorrectionCandidates(transactionId).then((result) => {
      if ("error" in result) setCandidateError(result.error);
      else setCandidates(result);
    }).catch(() => setCandidateError("追加できる品目を取得できませんでした"));
  };

  const refreshAfterConflict = (message: string) => {
    toast.error(message);
    setOpen(false);
    router.refresh();
    window.dispatchEvent(new Event("ledger-refresh"));
  };

  const run = async (dryRun: boolean) => {
    if (!allocations || !expected || pending) return;
    const key = inputKey;
    const requestGeneration = generation.current;
    setPending(true);
    setError(null);
    try {
      const result = await correctLinkedPurchaseAllocation({
        transaction_id: transactionId, expected_tx_version: snapshot.version, allocations,
        expected_items: expected, reason: trimmedReason, dry_run: dryRun,
      });
      if (requestGeneration !== generation.current) return;
      if ("error" in result) {
        if (CONFLICT_KEYS.includes(result.errorKey ?? "")) {
          refreshAfterConflict(result.error);
          return;
        }
        setError(result.error);
        return;
      }
      if (dryRun) {
        setPreview({ key, result: result.data });
        setConfirmed(false);
        return;
      }
      toast.success(result.data.noop ? "変更はありませんでした" : "紐付けを訂正しました");
      setOpen(false);
      router.refresh();
      window.dispatchEvent(new Event("ledger-refresh"));
    } catch {
      setError("紐付けの訂正に失敗しました。再読み込みして確認してください");
    } finally {
      setPending(false);
    }
  };

  const updateRows = (next: Row[]) => {
    setRows(next);
    invalidate();
  };

  return <>
    <Button size="sm" variant="outline" onClick={start}>紐付けを訂正</Button>
    <Dialog open={open} onOpenChange={(value) => { if (!value && !pending) setOpen(false); }}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>返金済み購入の紐付けを訂正</DialogTitle>
          <DialogDescription>
            {description ? `「${description}」` : "この購入"}の支援金品目への内訳を訂正します。取引の金額・領収書・承認情報は変わりません。
          </DialogDescription>
        </DialogHeader>

        <p className="text-sm">領収書の金額: {formatCurrency(receiptAmount)}</p>
        {!expected && <p role="alert" className="text-sm text-destructive">購入情報を取得できません。再読み込みしてください</p>}

        <fieldset className="space-y-2" disabled={pending}>
          <legend className="text-sm font-medium">訂正後の内訳</legend>
          {rows.length === 0 && <p className="text-sm text-muted-foreground">すべての紐付けを外します。購入は班の通常の支出（返金済み）として残ります。</p>}
          {rows.map((row, index) => (
            <div key={row.itemId} className="flex items-end gap-2">
              <div className="flex-1 space-y-1">
                <Label htmlFor={`correction-amount-${row.itemId}`}>配分額（{row.name}）</Label>
                <Input
                  id={`correction-amount-${row.itemId}`}
                  type="number"
                  min={1}
                  step={1}
                  value={row.amount}
                  aria-invalid={parseYen(row.amount) === null}
                  onChange={(event) => updateRows(rows.map((r, i) => i === index ? { ...r, amount: event.target.value } : r))}
                />
              </div>
              <Button type="button" variant="outline" size="sm" onClick={() => updateRows(rows.filter((_, i) => i !== index))}>
                外す（{row.name}）
              </Button>
            </div>
          ))}
          {candidates?.addEnabled && addable.length > 0 && (
            <div className="flex items-end gap-2">
              <label className="flex-1 space-y-1 text-sm">
                <span className="block font-medium">追加する品目</span>
                <select aria-label="追加する品目" className="block w-full rounded-md border p-2" value={addItemId} onChange={(event) => setAddItemId(event.target.value)}>
                  <option value="">品目を選択してください</option>
                  {addable.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
                </select>
              </label>
              <Button type="button" variant="outline" size="sm" disabled={!addItemId} onClick={() => {
                const item = addable.find((candidate) => candidate.id === addItemId);
                if (!item) return;
                updateRows([...rows, { itemId: item.id, name: item.name, amount: "", base: null }]);
                setAddItemId("");
              }}>品目を追加</Button>
            </div>
          )}
          {candidateError && <p className="text-xs text-muted-foreground">{candidateError}（紐付けを外す・配分額を変える訂正はできます）</p>}
          <p className="text-sm">
            支援金対象外の金額: {total === null ? "配分額を確認してください" : formatCurrency(receiptAmount - total)}
          </p>
          {overAllocated && <p role="alert" className="text-sm text-destructive">内訳の合計が領収書の金額を超えています</p>}
        </fieldset>

        <div className="space-y-1">
          <Label htmlFor="correction-reason">訂正理由（必須）</Label>
          <Textarea id="correction-reason" maxLength={1000} value={reason} disabled={pending}
            onChange={(event) => { setReason(event.target.value); invalidate(); }} />
          <p className="text-xs text-muted-foreground">理由は監査ログに記録されます。</p>
        </div>

        {error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{error}</p>}

        {currentPreview && (
          <section aria-label="訂正内容の確認結果" className="space-y-2 rounded-md border p-3 text-sm">
            {currentPreview.self_involved && (
              <p role="alert" className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-warning-foreground">
                あなたが作成した購入、またはあなたが申請者の品目が含まれています。自分が関係する訂正として、理由とともに監査ログに記録されます。
              </p>
            )}
            {currentPreview.noop ? <p>現在の内訳と同じため、変更はありません。</p> : <>
              <p>支援金対象外の金額: {formatCurrency(currentPreview.preview.unallocated_before)} → {formatCurrency(currentPreview.preview.unallocated_after)}</p>
              <ul className="space-y-1">
                {currentPreview.preview.items.map((item) => (
                  <li key={item.id}>
                    {names.get(item.id) ?? "閲覧できない項目"}（{getStatusDisplay("subsidy", item.status).label}）:
                    確認済み購入額 {formatCurrency(item.confirmed_total_before)} → {formatCurrency(item.confirmed_total_after)}
                    {item.warnings.map((warning) => <span key={warning} className="block text-warning-foreground">{correctionItemWarningMessage(warning)}</span>)}
                  </li>
                ))}
              </ul>
              <label className="flex items-start gap-2 font-medium">
                <input type="checkbox" className="mt-1" checked={confirmed} disabled={pending} onChange={(event) => setConfirmed(event.target.checked)} />
                <span>訂正内容を確認しました（理由とともに監査ログに記録されます）</span>
              </label>
            </>}
          </section>
        )}

        <div className="flex flex-wrap justify-end gap-2">
          <Button type="button" variant="outline" disabled={!canPreview} onClick={() => void run(true)}>
            {pending && !currentPreview ? "確認中…" : "訂正内容を確認"}
          </Button>
          <Button type="button" disabled={!canExecute} onClick={() => void run(false)}>
            {pending && currentPreview ? "訂正中…" : "訂正する"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  </>;
}
