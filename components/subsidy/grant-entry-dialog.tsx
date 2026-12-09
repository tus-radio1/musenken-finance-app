"use client";

/**
 * 支援課入金の登録 (PR7 spec 5.1, 8.2, 8.3)。
 * 支援課から通知された実際の入金額・入金日・入金先の財布を入力し、同じ会計
 * グループの品目に配分する。申請者が異なる品目にもまとめて配分できる。
 * 受領見込み額は計算せず、配分額も自動では入力しない (Q4 = C)。
 * 登録は「入金確認待ち」で保存され、確認は別の操作として行う。
 * 送信結果が不明なときは同じ内容・同じ登録番号でだけ再送信できる。
 */

import { useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { FileDropzone } from "@/components/receipt/file-dropzone";
import { discardReceiptUpload } from "@/app/actions";
import { useReceiptUpload } from "@/components/receipt/use-receipt-upload";
import { createSubsidyGrant, fetchGrantTransaction } from "@/app/(authenticated)/subsidies/grant-actions";
import { formatCurrency } from "@/lib/format";
import {
  GRANT_CREATE_UNCERTAIN_MESSAGE,
  GRANT_DRAFT_PROBLEM_MESSAGES,
  GRANT_NO_EXPECTED_MESSAGE,
  canSendGrantCreate,
  changeGrantGroup,
  confirmationTargetFromFetch,
  evaluateGrantDraft,
  grantCreateFailureOutcome,
  shouldDiscardGrantEvidence,
  grantWalletLabel,
  grantCandidatesForGroup,
  grantCreateKey,
  parseGrantYen,
  toggleGrantRow,
  type GrantCandidate,
  type GrantCreateAttempt,
  type GrantDraft,
  type GrantHistoryEntry,
  type GrantResult,
  type GrantWallet,
} from "@/lib/subsidy-grant";
import { GrantConfirmDialog } from "./grant-confirm-dialog";

type Props = {
  initialDraft: GrantDraft;
  candidates: GrantCandidate[];
  groups: { id: string; name: string }[];
  wallets: GrantWallet[];
  isAdmin: boolean;
  onClose: () => void;
  /** Applied create or confirmation: the page refreshes its data. */
  onChanged: () => void;
  onConflict: (message: string) => void;
  /** Refresh page data while keeping this dialog (and its registration number). */
  onRefresh: () => void;
  onReload: () => void;
  /** Page data is being refreshed: item versions may be stale, so wait before sending. */
  dataStale?: boolean;
};

export function GrantEntryDialog({ initialDraft, candidates, groups, wallets, isAdmin, onClose, onChanged, onConflict, onRefresh, onReload, dataStale = false }: Props) {
  const [draft, setDraft] = useState(initialDraft);
  const [attempt, setAttempt] = useState<GrantCreateAttempt>(() => ({ transactionId: crypto.randomUUID(), uncertainKey: null }));
  const [uploaded, setUploaded] = useState<{ file: File; path: string } | null>(null);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [registered, setRegistered] = useState<GrantResult | null>(null);
  const [confirmEntry, setConfirmEntry] = useState<GrantHistoryEntry | null>(null);
  const [fetchError, setFetchError] = useState<string | null>(null);
  const [fetching, setFetching] = useState(false);
  // React state alone does not stop two clicks in one frame.
  const inFlight = useRef(false);
  const receipt = useReceiptUpload();

  const groupCandidates = grantCandidatesForGroup(candidates, draft.groupId);
  const candidateGroups = groups.filter((group) => candidates.some((item) => item.accounting_group_id === group.id));
  const receiptPath = receipt.file && uploaded?.file === receipt.file ? uploaded.path : null;
  const evaluation = evaluateGrantDraft(draft, candidates, receiptPath);
  const frozen = attempt.uncertainKey !== null;
  const amount = parseGrantYen(draft.amount);

  const update = (next: GrantDraft) => {
    if (frozen) return;
    setDraft(next);
    setError(null);
  };

  const discardEvidence = (path: string) => {
    setUploaded(null);
    void discardReceiptUpload(path).catch((error) => console.error("Grant evidence cleanup failed", error));
  };

  const close = () => {
    if (inFlight.current) return;
    if (uploaded && shouldDiscardGrantEvidence({ pathExists: true, registered: !!registered, uncertain: frozen })) discardEvidence(uploaded.path);
    onClose();
  };

  const submit = async () => {
    if (pending || inFlight.current || registered || dataStale) return;
    inFlight.current = true;
    setPending(true);
    setError(null);
    // Set once the create request may have reached the server.
    let sentKey: string | null = null;
    try {
      let path = receiptPath;
      if (receipt.file && !path) {
        const result = await receipt.upload();
        if (result.error !== undefined) { setError(result.error); return; }
        // Never clean up evidence that a create in flight may reference (spec 6.6).
        receipt.retain(result.filePath);
        setUploaded({ file: receipt.file, path: result.filePath });
        path = result.filePath;
      }
      const current = evaluateGrantDraft(draft, candidates, path);
      if (!current.ok) { if (path) discardEvidence(path); setError(current.problems.map((problem) => GRANT_DRAFT_PROBLEM_MESSAGES[problem]).join(" / ")); return; }
      const key = grantCreateKey(current.input);
      if (!canSendGrantCreate(attempt, key)) { setError(GRANT_CREATE_UNCERTAIN_MESSAGE); return; }
      sentKey = key;
      const result = await createSubsidyGrant({ transaction_id: attempt.transactionId, ...current.input });
      if ("error" in result) {
        // Never a new UUID here; a stale item version refreshes the candidates, never auto-retries.
        const outcome = grantCreateFailureOutcome(attempt, key, { thrown: false, ...result });
        setAttempt(outcome.attempt);
        if (path && shouldDiscardGrantEvidence({ pathExists: true, registered: false, uncertain: outcome.attempt.uncertainKey !== null })) discardEvidence(path);
        setError(outcome.message);
        if (outcome.refresh) onRefresh();
        return;
      }
      setRegistered(result.data);
      onChanged();
    } catch {
      if (sentKey === null) {
        setError("入金を登録できませんでした。もう一度お試しください");
      } else {
        // The request may have committed: freeze the draft under the same UUID.
        const outcome = grantCreateFailureOutcome(attempt, sentKey, { thrown: true });
        setAttempt(outcome.attempt);
        setError(outcome.message);
      }
    } finally {
      inFlight.current = false;
      setPending(false);
    }
  };

  /** A deliberate new payment: new UUID, inputs editable again. */
  const startOver = () => {
    setAttempt({ transactionId: crypto.randomUUID(), uncertainKey: null });
    setError(null);
  };

  const openConfirmation = async () => {
    if (!registered?.transaction_id || fetching) return;
    setFetching(true);
    setFetchError(null);
    try {
      // Replayed or not, the confirmation always starts from a fresh read (spec 3.4).
      const target = confirmationTargetFromFetch(await fetchGrantTransaction(registered.transaction_id));
      if ("error" in target) setFetchError(target.error);
      else setConfirmEntry(target.entry);
    } catch {
      setFetchError("入金の最新の状態を取得できませんでした。再読み込みしてください");
    } finally {
      setFetching(false);
    }
  };

  if (confirmEntry) {
    return <GrantConfirmDialog
      entry={confirmEntry}
      onClose={onClose}
      onApplied={() => { onChanged(); onClose(); }}
      onConflict={(message) => { onConflict(message); onClose(); }}
      onReload={onReload}
    />;
  }

  return (
    <Dialog open onOpenChange={(open) => { if (!open) close(); }}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>支援課入金を登録</DialogTitle>
          <DialogDescription>
            支援課から通知された実際の入金を登録します。登録後は「入金確認待ち」となり、確認は別の操作で行います。
          </DialogDescription>
        </DialogHeader>

        {registered ? (
          <div className="space-y-3 text-sm">
            <p role="status" className="rounded-md border p-3">
              {registered.replayed
                ? "この入金はすでに登録されていました。二重には登録していません。"
                : "入金を登録しました（入金確認待ち）。"}
            </p>
            {fetchError && <p role="alert" className="text-destructive">{fetchError}</p>}
            <div className="flex flex-wrap justify-end gap-2">
              <Button type="button" variant="outline" disabled={fetching} onClick={() => void openConfirmation()}>
                {fetching ? "読み込み中…" : "続けて入金を確認"}
              </Button>
              <Button type="button" onClick={onClose}>閉じる</Button>
            </div>
          </div>
        ) : <>
          <p className="rounded-md border bg-muted/40 p-3 text-sm">{GRANT_NO_EXPECTED_MESSAGE}</p>
          <fieldset className="space-y-3" disabled={pending || frozen}>
            <label className="block space-y-1 text-sm">
              <span className="block font-medium">会計グループ</span>
              <select aria-label="会計グループ" className="block w-full rounded-md border p-2" value={draft.groupId}
                onChange={(event) => update(changeGrantGroup(draft, event.target.value))}>
                <option value="">会計グループを選択してください</option>
                {candidateGroups.map((group) => <option key={group.id} value={group.id}>{group.name}</option>)}
              </select>
            </label>
            <p className="text-xs text-muted-foreground">
              1件の入金は1つの会計グループにだけ配分できます。複数のグループ分がまとめて振り込まれた場合は、グループごとに分けて登録し、合計を通帳の金額と照合してください。
            </p>

            {draft.groupId && (
              <div className="space-y-2">
                <p className="text-sm font-medium">配分する品目（領収書提出済の品目）</p>
                {groupCandidates.length === 0 && <p className="text-sm text-muted-foreground">このグループに入金を登録できる品目はありません</p>}
                {groupCandidates.map((item) => {
                  const row = draft.rows.find((current) => current.itemId === item.id);
                  return (
                    <div key={item.id} className="space-y-1 rounded-md border p-2 text-sm">
                      <label className="flex items-start gap-2">
                        <input type="checkbox" className="mt-1" checked={!!row} aria-label={`配分する（${item.name}）`}
                          onChange={() => update(toggleGrantRow(draft, candidates, item.id))} />
                        <span>
                          {item.name}（申請者: {item.applicant_name ?? "不明"}）
                          <span className="block text-xs text-muted-foreground">
                            申請額 {formatCurrency(item.requested_amount)} / 算定額 {item.approved_amount === null ? "未登録" : formatCurrency(item.approved_amount)}
                          </span>
                        </span>
                      </label>
                      {row && (
                        <div className="space-y-1 pl-6">
                          <Label htmlFor={`grant-allocation-${item.id}`}>配分額（{item.name}）</Label>
                          <Input id={`grant-allocation-${item.id}`} type="number" min={1} step={1} value={row.amount}
                            aria-invalid={row.amount !== "" && parseGrantYen(row.amount) === null}
                            onChange={(event) => update({ ...draft, rows: draft.rows.map((current) => current.itemId === item.id ? { ...current, amount: event.target.value } : current) })} />
                        </div>
                      )}
                    </div>
                  );
                })}
              </div>
            )}

            <div className="grid gap-3 sm:grid-cols-2">
              <div className="space-y-1">
                <Label htmlFor="grant-date">入金日</Label>
                <Input id="grant-date" type="date" value={draft.date} onChange={(event) => update({ ...draft, date: event.target.value })} />
              </div>
              <div className="space-y-1">
                <Label htmlFor="grant-amount">入金額（円）</Label>
                <Input id="grant-amount" type="number" min={1} step={1} value={draft.amount}
                  onChange={(event) => update({ ...draft, amount: event.target.value })} />
              </div>
            </div>
            <p className="text-sm">
              配分の合計: {evaluation.total === null ? "配分額を確認してください" : formatCurrency(evaluation.total)}
              {amount !== null && evaluation.total !== null && amount !== evaluation.total && <span className="ml-2 text-destructive">（入金額との差 {formatCurrency(amount - evaluation.total)}）</span>}
            </p>

            <label className="block space-y-1 text-sm">
              <span className="block font-medium">入金先の財布</span>
              <select aria-label="入金先の財布" className="block w-full rounded-md border p-2" value={draft.walletId}
                onChange={(event) => update({ ...draft, walletId: event.target.value })}>
                <option value="">財布を選択してください</option>
                {wallets.map((wallet) => <option key={wallet.id} value={wallet.id}>{grantWalletLabel(wallet)}</option>)}
              </select>
            </label>

            <div className="space-y-1">
              <Label htmlFor="grant-description">摘要</Label>
              <Input id="grant-description" maxLength={1000} value={draft.description} onChange={(event) => update({ ...draft, description: event.target.value })} />
            </div>
            <div className="space-y-1">
              <Label htmlFor="grant-remarks">備考</Label>
              <Textarea id="grant-remarks" maxLength={1000} value={draft.remarks} onChange={(event) => update({ ...draft, remarks: event.target.value })} />
            </div>
            {isAdmin && (
              <div className="space-y-1">
                <Label htmlFor="grant-reason">理由（過去年度の品目・入金日のときは必須）</Label>
                <Textarea id="grant-reason" maxLength={1000} value={draft.reason} onChange={(event) => update({ ...draft, reason: event.target.value })} />
              </div>
            )}
            <FileDropzone label="証憑（任意）" file={receipt.file} onFileChange={(file) => { if (uploaded && shouldDiscardGrantEvidence({ pathExists: true, registered: !!registered, uncertain: frozen })) discardEvidence(uploaded.path); receipt.setFile(file); setError(null); }}
              disabled={pending || frozen} error={receipt.error} />
          </fieldset>

          {error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{error}</p>}
          {frozen && (
            <p className="text-xs text-muted-foreground">
              「新しい入金として入力し直す」は、前回の送信が登録されていないことを入金履歴で確認してから使ってください。二重登録の原因になります。
            </p>
          )}
          {frozen && (
            <div className="flex flex-wrap justify-end gap-2">
              <Button type="button" variant="outline" onClick={onRefresh}>最新の状態を読み込む</Button>
              <Button type="button" variant="outline" onClick={startOver}>新しい入金として入力し直す</Button>
            </div>
          )}
          {dataStale && <p role="status" className="text-xs text-muted-foreground">最新の状態を読み込んでいます…</p>}
          <div className="flex flex-wrap justify-end gap-2">
            <Button type="button" disabled={pending || dataStale || !evaluation.ok && !frozen} onClick={() => void submit()}>
              {pending ? "登録中…" : frozen ? "同じ内容で再送信" : "入金を登録"}
            </Button>
          </div>
        </>}
      </DialogContent>
    </Dialog>
  );
}
