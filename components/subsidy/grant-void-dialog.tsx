"use client";

/**
 * 確認済みの支援課入金の記録訂正 (PR7 spec 5.5, Q1 = A, 管理者のみ)。
 * 重複登録や金額の誤りなど「記録の誤り」を訂正する操作で、実際の返金ではない。
 * 入金と配分は履歴として残り、受領済の品目は領収書提出済に戻る。
 */

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { voidSubsidyGrant } from "@/app/(authenticated)/subsidies/grant-actions";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import {
  GRANT_VOID_ACKNOWLEDGEMENT,
  canExecuteGrantPreview,
  grantExpectedItems,
  grantPreviewKey,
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

export function GrantVoidDialog({ entry, onClose, onApplied, onConflict, onReload, receivedBefore }: Props) {
  const [reason, setReason] = useState("");
  const [acknowledged, setAcknowledged] = useState(false);
  const operation = useGrantOperation(voidSubsidyGrant, { onApplied, onConflict });

  const expected = grantExpectedItems(entry);
  const trimmed = reason.trim();
  const input = expected && trimmed ? {
    transaction_id: entry.transactionId,
    expected_tx_version: entry.version,
    expected_items: expected,
    reason: trimmed,
    recording_error_confirmed: acknowledged,
  } : null;
  const key = input ? grantPreviewKey(input) : "";
  const preview = operation.previewFor(key);
  const names = new Map(entry.allocations.map((row) => [row.itemId, row.name ?? "閲覧できない品目"]));
  const canExecute = !!input && canExecuteGrantPreview({
    preview, previewKey: preview ? key : null, currentKey: key, pending: operation.pending, uncertain: operation.uncertain,
    reason, acknowledgementRequired: true, acknowledged,
  });

  return (
    <Dialog open onOpenChange={(open) => { if (!open && !operation.pending) onClose(); }}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>入金確認の記録を訂正</DialogTitle>
          <DialogDescription>
            {formatStoredDate(entry.date)} に確認済みの入金 {formatCurrency(entry.amount)} を、記録の誤りとして取り消します（管理者のみ）。
          </DialogDescription>
        </DialogHeader>

        <div className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">
          <p>重複登録や金額の入力ミスなど、記録の誤りを直すための操作です。支援課へ実際に返金した場合には使わないでください。</p>
          <p>入金と配分の記録は履歴として残ります。受領済の品目は領収書提出済に戻り、確認後に改めて受領の完了が必要です。</p>
        </div>

        {!expected && <p role="alert" className="text-sm text-destructive">閲覧できない品目が含まれるため訂正できません。再読み込みしてください</p>}
        <div className="space-y-1">
          <Label htmlFor="grant-void-reason">訂正理由（必須）</Label>
          <Textarea
            id="grant-void-reason"
            maxLength={1000}
            value={reason}
            disabled={operation.pending || operation.uncertain}
            onChange={(event) => { setReason(event.target.value); operation.invalidate(); }}
          />
        </div>
        <label className="flex items-start gap-2 rounded-md border p-3 text-sm font-medium">
          <input
            type="checkbox"
            className="mt-1"
            checked={acknowledged}
            disabled={operation.pending || operation.uncertain}
            onChange={(event) => { setAcknowledged(event.target.checked); operation.invalidate(); }}
          />
          <span>{GRANT_VOID_ACKNOWLEDGEMENT}</span>
        </label>

        {operation.error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{operation.error}</p>}
        {operation.uncertain && <div className="flex justify-end"><Button type="button" variant="outline" onClick={onReload}>再読み込み</Button></div>}
        {preview && <GrantPreview result={preview} names={names} receivedBefore={receivedBefore} label="記録訂正の確認結果" />}

        <div className="flex flex-wrap justify-end gap-2">
          <Button type="button" variant="outline" disabled={!input || operation.pending || operation.uncertain} onClick={() => { if (input) void operation.runPreview(input, key); }}>
            {operation.pending && !preview ? "確認中…" : "訂正内容を確認"}
          </Button>
          <Button type="button" variant="destructive" disabled={!canExecute} onClick={() => { if (input && canExecute) void operation.execute(input, key); }}>
            {operation.pending && preview ? "訂正中…" : "記録を訂正"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
