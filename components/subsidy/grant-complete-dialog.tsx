"use client";

/**
 * 記録済みの入金で受領を完了 (PR7 spec 5.4)。
 * 分割入金の最後を「完了」にしなかった場合や、受領済から戻した品目を再び
 * 受領済にする場合に使う。新しい入金は登録せず、理由は必須。
 */

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { completeSubsidyGrantItems } from "@/app/(authenticated)/subsidies/grant-actions";
import { formatCurrency } from "@/lib/format";
import {
  GRANT_COMPLETE_EXISTING_MESSAGE,
  canExecuteGrantPreview,
  grantPreviewKey,
  type ExpectedGrantItem,
  type GrantResult,
} from "@/lib/subsidy-grant";
import { GrantPreview } from "./grant-preview";
import { useGrantOperation } from "./use-grant-operation";

type Props = {
  item: ExpectedGrantItem & { name: string; receivedTotal: number };
  onClose: () => void;
  onApplied: (result: GrantResult) => void;
  onConflict: (message: string) => void;
  onReload: () => void;
};

export function GrantCompleteDialog({ item, onClose, onApplied, onConflict, onReload }: Props) {
  const [reason, setReason] = useState("");
  const operation = useGrantOperation(completeSubsidyGrantItems, { onApplied, onConflict });
  const trimmed = reason.trim();
  const input = trimmed ? {
    expected_items: [{ id: item.id, status: item.status, version: item.version }],
    reason: trimmed,
  } : null;
  const key = input ? grantPreviewKey(input) : "";
  const preview = operation.previewFor(key);
  const canExecute = !!input && canExecuteGrantPreview({
    preview, previewKey: preview ? key : null, currentKey: key, pending: operation.pending, uncertain: operation.uncertain, reason,
  });

  return (
    <Dialog open onOpenChange={(open) => { if (!open && !operation.pending) onClose(); }}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>記録済みの入金で受領を完了</DialogTitle>
          <DialogDescription>「{item.name}」（実受領額 {formatCurrency(item.receivedTotal)}）</DialogDescription>
        </DialogHeader>
        <p className="rounded-md border p-3 text-sm font-medium">{GRANT_COMPLETE_EXISTING_MESSAGE}</p>
        <div className="space-y-1">
          <Label htmlFor="grant-complete-reason">理由（必須）</Label>
          <Textarea
            id="grant-complete-reason"
            maxLength={1000}
            value={reason}
            disabled={operation.pending || operation.uncertain}
            onChange={(event) => { setReason(event.target.value); operation.invalidate(); }}
          />
          <p className="text-xs text-muted-foreground">理由は監査ログに記録されます。</p>
        </div>
        {operation.error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{operation.error}</p>}
        {operation.uncertain && <div className="flex justify-end"><Button type="button" variant="outline" onClick={onReload}>再読み込み</Button></div>}
        {preview && <GrantPreview result={preview} names={new Map([[item.id, item.name]])} label="受領完了の確認結果" />}
        <div className="flex flex-wrap justify-end gap-2">
          <Button type="button" variant="outline" disabled={!input || operation.pending || operation.uncertain} onClick={() => { if (input) void operation.runPreview(input, key); }}>
            {operation.pending && !preview ? "確認中…" : "完了内容を確認"}
          </Button>
          <Button type="button" disabled={!canExecute} onClick={() => { if (input && canExecute) void operation.execute(input, key); }}>
            {operation.pending && preview ? "処理中…" : "受領を完了"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
