"use client";

/**
 * 支援課入金の確認 (PR7 spec 5.2, 8.3)。
 * 品目ごとの「この品目の入金を完了する」は初期状態で未選択。何も選ばなければ
 * 分割入金として確認する。確認 (dry-run) の結果を見てから実行し、入力を変えると
 * 確認結果は無効になる。登録した本人も確認できる (1人の会計で完結できる)。
 */

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { confirmSubsidyGrant } from "@/app/(authenticated)/subsidies/grant-actions";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import {
  anyGrantCompletion,
  canExecuteGrantPreview,
  grantExpectedItems,
  grantPreviewKey,
  initialGrantCompletions,
  previewNeedsOverpaymentAcknowledgement,
  grantConfirmDefiniteFailureMessage,
  setGrantCompletion,
  type GrantHistoryEntry,
  type GrantResult,
} from "@/lib/subsidy-grant";
import { GrantPreview } from "./grant-preview";
import { useGrantOperation } from "./use-grant-operation";

type Props = {
  entry: GrantHistoryEntry;
  onClose: () => void;
  onApplied: (result: GrantResult) => void;
  onConflict: (message: string) => void;
  onReload: () => void;
  receivedBefore?: Map<string, number>;
};

export function GrantConfirmDialog({ entry, onClose, onApplied, onConflict, onReload, receivedBefore }: Props) {
  const [completions, setCompletions] = useState(() => initialGrantCompletions(entry));
  const [reason, setReason] = useState("");
  const [ackPrompted, setAckPrompted] = useState(false);
  const [acknowledged, setAcknowledged] = useState(false);
  const operation = useGrantOperation(confirmSubsidyGrant, {
    onApplied, onConflict,
    onDefiniteFailure: (key, input) => {
      const message = grantConfirmDefiniteFailureMessage(key, input);
      if (!message) return;
      setAckPrompted(false);
      setAcknowledged(false);
      return message;
    },
  });

  const expected = grantExpectedItems(entry);
  const input = expected && {
    transaction_id: entry.transactionId,
    expected_tx_version: entry.version,
    item_completions: completions,
    expected_items: expected,
    reason: reason.trim() || null,
    overpayment_confirmed: ackPrompted && acknowledged,
  };
  const key = input ? grantPreviewKey(input) : "";
  const preview = operation.previewFor(key);
  const names = new Map(entry.allocations.map((row) => [row.itemId, row.name ?? "閲覧できない品目"]));
  const completing = anyGrantCompletion(completions);
  const canExecute = canExecuteGrantPreview({
    preview, previewKey: preview ? key : null, currentKey: key, pending: operation.pending,
    uncertain: operation.uncertain, reason,
    acknowledgementRequired: ackPrompted && previewNeedsOverpaymentAcknowledgement(preview), acknowledged,
  });

  const runPreview = async () => {
    if (!input) return;
    await operation.runPreview(input, key);
  };
  // The acknowledgement appears once the database reports an overpayment.
  if (preview && previewNeedsOverpaymentAcknowledgement(preview) && !ackPrompted) setAckPrompted(true);

  return (
    <Dialog open onOpenChange={(open) => { if (!open && !operation.pending) onClose(); }}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>支援課入金を確認</DialogTitle>
          <DialogDescription>
            {formatStoredDate(entry.date)} の入金 {formatCurrency(entry.amount)}（{entry.walletName ?? "財布不明"}）を確認します。登録した本人も確認できます。
          </DialogDescription>
        </DialogHeader>

        {!expected && <p role="alert" className="text-sm text-destructive">閲覧できない品目が含まれるため確認できません。再読み込みしてください</p>}

        <fieldset className="space-y-2" disabled={operation.pending || operation.uncertain}>
          <legend className="text-sm font-medium">品目ごとの配分と受領の完了</legend>
          {entry.allocations.map((row) => {
            const checked = completions.find((item) => item.subsidy_item_id === row.itemId)?.complete ?? false;
            return (
              <div key={row.itemId} className="rounded-md border p-2 text-sm">
                <p className="font-medium">{row.name ?? "閲覧できない品目"}: {formatCurrency(row.allocatedAmount)}</p>
                <label className="mt-1 flex items-start gap-2">
                  <input
                    type="checkbox"
                    className="mt-1"
                    aria-label={`この品目の入金を完了する（${row.name ?? "閲覧できない品目"}）`}
                    checked={checked}
                    onChange={(event) => {
                      setCompletions(setGrantCompletion(completions, row.itemId, event.target.checked));
                      operation.invalidate();
                    }}
                  />
                  <span>この品目の入金を完了する</span>
                </label>
              </div>
            );
          })}
          <p className="text-xs text-muted-foreground">
            何も選ばない場合は分割入金として確認し、品目は領収書提出済のままです。未確認の別の入金がある品目は完了できません。
          </p>
        </fieldset>

        <div className="space-y-1">
          <Label htmlFor="grant-confirm-reason">理由{preview?.reason_required ? "（必須）" : "（不足額・超過額があるときは必須）"}</Label>
          <Textarea
            id="grant-confirm-reason"
            maxLength={1000}
            value={reason}
            disabled={operation.pending || operation.uncertain}
            onChange={(event) => { setReason(event.target.value); operation.invalidate(); }}
          />
          <p className="text-xs text-muted-foreground">理由は監査ログに記録されます。</p>
        </div>

        {ackPrompted && (
          <label className="flex items-start gap-2 rounded-md border p-3 text-sm">
            <input
              type="checkbox"
              className="mt-1"
              checked={acknowledged}
              disabled={operation.pending || operation.uncertain}
              onChange={(event) => { setAcknowledged(event.target.checked); operation.invalidate(); }}
            />
            <span>算定額または確認済みの購入額を上回る入金であることを確認しました（実際の金額のまま記録します）</span>
          </label>
        )}

        {operation.error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{operation.error}</p>}
        {operation.uncertain && <div className="flex justify-end"><Button type="button" variant="outline" onClick={onReload}>再読み込み</Button></div>}
        {preview && <GrantPreview result={preview} names={names} receivedBefore={receivedBefore} label="入金確認の確認結果" />}

        <div className="flex flex-wrap justify-end gap-2">
          <Button type="button" variant="outline" disabled={!input || operation.pending || operation.uncertain} onClick={() => void runPreview()}>
            {operation.pending && !preview ? "確認中…" : "確認内容を表示"}
          </Button>
          <Button type="button" disabled={!canExecute || !input} onClick={() => { if (input && canExecute) void operation.execute(input, key); }}>
            {operation.pending && preview ? "処理中…" : completing ? "入金を確認して受領を完了" : "分割入金として確認"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
