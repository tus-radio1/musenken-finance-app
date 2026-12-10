"use client";

/**
 * 却下理由の入力ダイアログ。理由（必須・最大 500 文字）を入力して却下を確定する。
 * 検証規則は lib/rejected-reason.ts（Server Action と共通）。
 */

import { useState } from "react";
import { Loader2 } from "lucide-react";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import {
  REJECTED_REASON_MAX_LENGTH,
  parseRejectedReason,
} from "@/lib/rejected-reason";

type Props = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  pending?: boolean;
  /** Called with the trimmed, validated reason. */
  onConfirm: (reason: string) => void | Promise<void>;
};

export function RejectDialog({
  open,
  onOpenChange,
  pending = false,
  onConfirm,
}: Props) {
  const [reason, setReason] = useState("");
  const [touched, setTouched] = useState(false);
  const parsed = parseRejectedReason(reason);
  const showError = touched && !parsed.ok;

  const handleOpenChange = (next: boolean) => {
    if (pending) return;
    if (!next) {
      setReason("");
      setTouched(false);
    }
    onOpenChange(next);
  };

  const handleConfirm = async () => {
    if (pending) return;
    setTouched(true);
    if (!parsed.ok) return;
    await onConfirm(parsed.reason);
  };

  return (
    <AlertDialog open={open} onOpenChange={handleOpenChange}>
      <AlertDialogContent className={DIALOG_WIDTH_CLASS.confirm}>
        <AlertDialogHeader>
          <AlertDialogTitle>申請を却下しますか？</AlertDialogTitle>
          <AlertDialogDescription>
            却下理由は申請者に表示されます。
          </AlertDialogDescription>
        </AlertDialogHeader>
        <div className="space-y-2">
          <label htmlFor="reject-reason" className="text-sm font-medium">
            却下理由（必須）
          </label>
          <Textarea
            id="reject-reason"
            value={reason}
            maxLength={REJECTED_REASON_MAX_LENGTH}
            rows={4}
            disabled={pending}
            aria-invalid={showError}
            aria-describedby="reject-reason-hint"
            onChange={(e) => setReason(e.target.value)}
            onBlur={() => setTouched(true)}
          />
          <div className="flex items-start justify-between gap-2 text-xs">
            <p
              id="reject-reason-hint"
              role={showError ? "alert" : undefined}
              className={showError ? "text-destructive" : "text-muted-foreground"}
            >
              {showError && !parsed.ok
                ? parsed.error
                : `${REJECTED_REASON_MAX_LENGTH}文字以内で入力してください`}
            </p>
            <span className="shrink-0 text-muted-foreground">
              {reason.length} / {REJECTED_REASON_MAX_LENGTH}
            </span>
          </div>
        </div>
        <AlertDialogFooter>
          <AlertDialogCancel disabled={pending}>キャンセル</AlertDialogCancel>
          <Button
            type="button"
            variant="destructive"
            onClick={handleConfirm}
            disabled={pending || !parsed.ok}
          >
            {pending ? (
              <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" />
            ) : null}
            却下する
          </Button>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
