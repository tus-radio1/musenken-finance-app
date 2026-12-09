"use client";

import { useReducer, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { getStatusDisplay } from "@/lib/status-display";
import { conversionErrorMessage, conversionMessages, conversionWarningMessage, type Inventory } from "@/lib/subsidy-conversion";
import { executeSubsidyConversion, previewSubsidyConversion, searchConversionPurchases } from "@/app/(authenticated)/subsidies/conversion-actions";
import { canExecuteConversion, conversionAttachmentRequirement, conversionBlockerText, conversionFailureNeedsReload, conversionPreviewReducer, initialConversionPreviewState, startConversionFlight, visibleConversionBlockers } from "@/lib/subsidy-conversion-ui";

type Item = Extract<Inventory["items"][number], { deleted: false }>;
const yen = (amount: number) => `¥${amount.toLocaleString("ja-JP")}`;
const signed = (amount: number) => `${amount < 0 ? "−" : amount > 0 ? "+" : ""}${yen(Math.abs(amount))}`;

export function ConversionPurchaseSectionHeader({ status, actualAmount, hasItemReceipt }: {
  status: string; actualAmount: number | null; hasItemReceipt: boolean;
}) {
  const requirement = conversionAttachmentRequirement(status, actualAmount, hasItemReceipt);
  if (!requirement.visible) return null;
  return <h3 className="font-semibold">紐付ける経費申請{requirement.required && "（移行に必須）"}</h3>;
}

export function ConversionPreviewDialog({ item, year, flag, applicant, group, onClose }: {
  item: Item; year: number | null; flag: boolean; applicant: string; group: string; onClose: () => void;
}) {
  const router = useRouter();
  const [reason, setReason] = useState("今年度の申請を新しい管理方式へ移行");
  const [allocations, setAllocations] = useState<Record<string, string>>({});
  const [{ preview, acknowledged: ack }, dispatchPreview] = useReducer(conversionPreviewReducer, initialConversionPreviewState);
  const [busy, setBusy] = useState(false);
  const inFlight = useRef(false);
  const [error, setError] = useState("");
  const [needsReload, setNeedsReload] = useState(false);
  const [query, setQuery] = useState("");
  const [searching, setSearching] = useState(false);
  type SearchResult = NonNullable<Awaited<ReturnType<typeof searchConversionPurchases>>["data"]>;
  const [found, setFound] = useState<SearchResult>([]);
  const candidates = [...new Map([...item.candidates, ...found].map((tx) => [tx.transaction_id, tx])).values()];
  async function search() {
    if (!item.accounting_group_id || searching) return;
    setSearching(true);
    invalidate("search");
    try {
      const result = await searchConversionPurchases(item.accounting_group_id, query);
      if (result.data) {
        setFound((previous) => [...previous, ...result.data]);
        if (!result.data.length) setError("検索条件に一致する経費申請がありません");
      } else setError(result.error ?? "検索に失敗しました");
    } catch {
      setError("検索に失敗しました");
    } finally {
      setSearching(false);
    }
  }
  function invalidate(reason: "allocation" | "reason" | "search" | "submit" = "submit") {
    dispatchPreview({ type: "invalidate", reason });
    setError("");
  }
  async function submit(execute: boolean) {
    if (inFlight.current || (execute && !canExecuteConversion({
      flag, acknowledged: ack, canExecute: preview?.data.can_execute ?? false, reason,
      busy, searching, needsReload,
    })) || (!execute && (searching || needsReload))) return;
    const input = {
      id: item.id, status: item.status, version: item.version, reason,
      transactions: allowPurchases ? candidates.filter((tx) => allocations[tx.transaction_id]).map((tx) => ({
        transaction_id: tx.transaction_id, expected_version: tx.version, allocated_amount: Number(allocations[tx.transaction_id]),
      })) : [],
    };
    if (!startConversionFlight(inFlight)) return;
    setBusy(true);
    invalidate();
    try {
      const result = execute && preview
        ? await executeSubsidyConversion({ ...preview.input, delta: preview.data.report_delta })
        : await previewSubsidyConversion(input);
      if (result.data?.applied) {
        onClose();
        router.refresh();
      } else if (result.data) {
        dispatchPreview({ type: "previewed", preview: { data: result.data, input } });
      } else {
        setError(result.error ?? "移行の結果を確認できませんでした");
        if (conversionFailureNeedsReload(execute, result.error ?? "")) setNeedsReload(true);
      }
    } catch {
      setError("通信に失敗しました。再読み込みして結果を確認してください");
      setNeedsReload(true);
    } finally {
      inFlight.current = false;
      setBusy(false);
    }
  }
  const delta = preview?.data.report_delta ?? item.report_delta;
  const { visible: allowPurchases } = conversionAttachmentRequirement(item.status, item.actual_amount, item.has_item_receipt);
  const warningCodes = new Set<string>(preview?.data.warnings ?? []);
  return (
    <Dialog open onOpenChange={(open) => { if (!open && !inFlight.current) onClose(); }}>
      <DialogContent className="max-h-[85vh] overflow-y-auto sm:max-w-2xl">
        <DialogHeader>
          <DialogTitle>{item.name}の移行プレビュー</DialogTitle>
          <DialogDescription>{applicant} / {group} / {getStatusDisplay("subsidy", item.status).label}</DialogDescription>
        </DialogHeader>
        <p>申請額 {yen(item.requested_amount ?? 0)} / 算定額 {yen(item.approved_amount ?? 0)} / 実経費額（旧方式） {yen(item.actual_amount ?? 0)}</p>
        <section>
          <h3 className="font-semibold">移行で集計から外れる旧方式の行</h3>
          {delta.expenses < 0 && <p>[{item.status === "unexecuted" ? "未執行" : "支援金支出"}] {item.name} {signed(delta.expenses)}</p>}
          {delta.income < 0 && <p>[支援金収入] {item.name} {yen(-delta.income)}</p>}
          {delta.income === 0 && delta.expenses === 0 && <p>該当する行はありません</p>}
        </section>
        <fieldset disabled={busy || searching || needsReload} className="space-y-3">
          {allowPurchases && <section>
            <ConversionPurchaseSectionHeader status={item.status} actualAmount={item.actual_amount} hasItemReceipt={item.has_item_receipt} />
            {item.accounting_group_id && <div className="flex flex-wrap gap-2">
              <input className="rounded border px-2" aria-label="同じ会計グループの経費申請を検索"
                value={query} maxLength={200} onChange={(event) => { setQuery(event.target.value); invalidate("search"); }} />
              <Button type="button" variant="outline" disabled={!query.trim()} onClick={search}>経費申請を検索</Button>
            </div>}
            {candidates.length === 0 && <p>候補がありません</p>}
            {candidates.map((tx) => (
              <label key={tx.transaction_id} className="block">
                {tx.date} {tx.description} {getStatusDisplay("transaction", tx.approval_status).label} {yen(tx.amount)}（残り {yen(tx.unallocated_amount)}）
                <input className="ml-2 w-28 rounded border px-2" type="number" min={1} max={tx.unallocated_amount} step={1}
                  aria-label={`${tx.date} ${tx.description ?? ""}の紐付け金額`}
                  value={allocations[tx.transaction_id] ?? ""} placeholder="金額（円）"
                  onChange={(event) => { setAllocations({ ...allocations, [tx.transaction_id]: event.target.value }); invalidate("allocation"); }} />
              </label>
            ))}
          </section>}
          <label className="block">理由
            <input className="mt-1 block w-full rounded border px-2 py-1" value={reason} maxLength={1000}
              onChange={(event) => { setReason(event.target.value); invalidate("reason"); }} />
          </label>
          <Button type="button" variant="outline" onClick={() => submit(false)}>影響を確認する</Button>
        </fieldset>
        <section>
          <h3 className="font-semibold">集計への影響（{year}年度 {group}）</h3>
          <p>支出 {signed(delta.expenses)} / 申請中 {signed(delta.pending)} / 収入 {signed(delta.income)} / 残額 {signed(delta.remaining)}</p>
          <p>財布の残高は変わりません</p>
        </section>
        {preview && <ul className="list-inside list-disc">
          {[...preview.data.warnings.map((code) => ({ code, transactionId: null as string | null })),
            ...visibleConversionBlockers(preview.data.blockers, flag)
              .map(({ code, transaction_id }) => ({ code, transactionId: transaction_id }))]
            .map(({ code, transactionId }, index) => {
              const message = warningCodes.has(code)
                ? conversionWarningMessage(code, preview.data)
                : conversionErrorMessage(code);
              const text = conversionBlockerText({ message: message ?? `確認が必要です（${code}）`, transactionId, candidates });
              return <li key={`${code}-${index}`}>{text}</li>;
            })}
        </ul>}
        {error && <p role="alert">{error}</p>}
        {needsReload && <Button variant="outline" onClick={() => { onClose(); router.refresh(); }}>再読み込み</Button>}
        {!flag && <p>{conversionMessages.subsidy_linked_feature_disabled}</p>}
        <label className="flex items-center gap-2">
          <input type="checkbox" checked={ack} disabled={busy || !preview?.data.can_execute} onChange={(event) => dispatchPreview({ type: "acknowledge", value: event.target.checked })} />
          内容を確認しました。移行は取り消せません
        </label>
        <Button disabled={!canExecuteConversion({ flag, acknowledged: ack, canExecute: preview?.data.can_execute ?? false, reason, busy, searching, needsReload })} onClick={() => submit(true)}>移行する</Button>
      </DialogContent>
    </Dialog>
  );
}
