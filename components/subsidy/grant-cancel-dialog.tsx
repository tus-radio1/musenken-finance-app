"use client";

/**
 * 未確認の支援課入金の取消 (PR7 spec 5.3)。
 * 誤った金額・日付・財布・配分の登録は、取消してから新しい入金として登録し直す。
 * 取消した記録は履歴として残り、証憑ファイルも削除しない。取消の成功は、
 * その後の登録し直しが失敗しても取消済みとして表示する。
 */

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { cancelSubsidyGrant } from "@/app/(authenticated)/subsidies/grant-actions";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import {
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
  /** Offered after a successful cancellation when new registration is enabled. */
  onReplace?: (entry: GrantHistoryEntry) => void;
};

export function GrantCancelDialog({ entry, onClose, onApplied, onConflict, onReload, onReplace }: Props) {
  const [reason, setReason] = useState("");
  const [cancelled, setCancelled] = useState(false);
  const operation = useGrantOperation(cancelSubsidyGrant, {
    onApplied: (result) => { setCancelled(true); onApplied(result); },
    onConflict,
  });

  const expected = grantExpectedItems(entry);
  const trimmed = reason.trim();
  const input = expected && trimmed ? {
    transaction_id: entry.transactionId,
    expected_tx_version: entry.version,
    expected_items: expected,
    reason: trimmed,
  } : null;
  const key = input ? grantPreviewKey(input) : "";
  const preview = operation.previewFor(key);
  const names = new Map(entry.allocations.map((row) => [row.itemId, row.name ?? "閲覧できない品目"]));
  const canExecute = !!input && canExecuteGrantPreview({
    preview, previewKey: preview ? key : null, currentKey: key, pending: operation.pending, uncertain: operation.uncertain, reason,
  });

  return (
    <Dialog open onOpenChange={(open) => { if (!open && !operation.pending) onClose(); }}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>未確認の入金を取消</DialogTitle>
          <DialogDescription>
            {formatStoredDate(entry.date)} の入金 {formatCurrency(entry.amount)} を取消します。記録と証憑は履歴として残ります。
          </DialogDescription>
        </DialogHeader>

        {cancelled ? (
          <div className="space-y-3 text-sm">
            <p role="status" className="rounded-md border p-3">入金を取消しました。取消した記録は「入金取消」として履歴に残ります。</p>
            <div className="flex flex-wrap justify-end gap-2">
              {onReplace && (
                <Button type="button" variant="outline" onClick={() => onReplace(entry)}>内容をコピーして新しい入金を登録</Button>
              )}
              <Button type="button" onClick={onClose}>閉じる</Button>
            </div>
          </div>
        ) : <>
          {!expected && <p role="alert" className="text-sm text-destructive">閲覧できない品目が含まれるため取消できません。再読み込みしてください</p>}
          <div className="space-y-1">
            <Label htmlFor="grant-cancel-reason">取消理由（必須）</Label>
            <Textarea
              id="grant-cancel-reason"
              maxLength={1000}
              value={reason}
              disabled={operation.pending || operation.uncertain}
              onChange={(event) => { setReason(event.target.value); operation.invalidate(); }}
            />
            <p className="text-xs text-muted-foreground">金額などを直す場合は、取消後に新しい入金として登録し直してください。</p>
          </div>
          {operation.error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{operation.error}</p>}
          {operation.uncertain && <div className="flex justify-end"><Button type="button" variant="outline" onClick={onReload}>再読み込み</Button></div>}
          {preview && <GrantPreview result={preview} names={names} label="入金取消の確認結果" />}
          <div className="flex flex-wrap justify-end gap-2">
            <Button type="button" variant="outline" disabled={!input || operation.pending || operation.uncertain} onClick={() => { if (input) void operation.runPreview(input, key); }}>
              {operation.pending && !preview ? "確認中…" : "取消内容を確認"}
            </Button>
            <Button type="button" variant="destructive" disabled={!canExecute} onClick={() => { if (input && canExecute) void operation.execute(input, key); }}>
              {operation.pending && preview ? "取消中…" : "入金を取消"}
            </Button>
          </div>
        </>}
      </DialogContent>
    </Dialog>
  );
}
