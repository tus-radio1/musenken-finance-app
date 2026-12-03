"use client";

import { Check, Copy } from "lucide-react";
import { useState } from "react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { formatTempPasswordExpiry } from "@/lib/password-policy";

export type RevealedPassword = {
  title: string;
  description: string;
  password: string;
  expiresAt: string | null;
};

type PasswordRevealDialogProps = {
  revealed: RevealedPassword | null;
  onClose: () => void;
};

/**
 * 初期パスワード・再発行パスワードを表示するダイアログ。
 * 見逃し防止のため、閉じるボタン（または Esc）で閉じるまで表示し続ける。
 */
export function PasswordRevealDialog({
  revealed,
  onClose,
}: PasswordRevealDialogProps) {
  const [copied, setCopied] = useState(false);

  const handleCopy = async () => {
    if (!revealed) return;
    try {
      await navigator.clipboard.writeText(revealed.password);
      setCopied(true);
      toast.success("パスワードをコピーしました");
    } catch {
      toast.error("コピーできませんでした。表示されたパスワードを書き写してください");
    }
  };

  const handleOpenChange = (open: boolean) => {
    if (open) return;
    setCopied(false);
    onClose();
  };

  const expiry = formatTempPasswordExpiry(revealed?.expiresAt);

  return (
    <Dialog open={!!revealed} onOpenChange={handleOpenChange}>
      <DialogContent
        className={DIALOG_WIDTH_CLASS.confirm}
        // 枠外クリックで誤って閉じないようにする
        onInteractOutside={(event) => event.preventDefault()}
      >
        <DialogHeader>
          <DialogTitle>{revealed?.title}</DialogTitle>
          <DialogDescription>{revealed?.description}</DialogDescription>
        </DialogHeader>
        <div className="space-y-3">
          <div className="flex items-center gap-2 rounded-md border bg-muted px-3 py-2">
            <code
              className="flex-1 break-all font-mono text-base"
              data-testid="revealed-password"
            >
              {revealed?.password}
            </code>
            <Button
              type="button"
              variant="outline"
              size="sm"
              className="shrink-0 gap-1"
              onClick={handleCopy}
            >
              {copied ? (
                <Check className="h-3.5 w-3.5" aria-hidden="true" />
              ) : (
                <Copy className="h-3.5 w-3.5" aria-hidden="true" />
              )}
              {copied ? "コピー済み" : "コピー"}
            </Button>
          </div>
          <p className="text-xs text-muted-foreground">
            本人に伝えてください。初回ログイン後にパスワードの変更が必要です。
            {expiry ? `このパスワードの有効期限は ${expiry} までです。` : ""}
            この画面を閉じると再表示できません。
          </p>
        </div>
        <DialogFooter>
          <Button type="button" onClick={() => handleOpenChange(false)}>
            閉じる
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
