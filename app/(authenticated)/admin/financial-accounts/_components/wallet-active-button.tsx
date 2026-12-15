"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Pause, Play } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { setFinancialAccountActive } from "../actions";

type Props = {
  id: string;
  name: string;
  /** Current state; the button switches it. */
  isActive: boolean;
  /** Set when the app already knows the database will refuse the deactivation. */
  blockedReason?: string;
};

export function WalletActiveButton({ id, name, isActive, blockedReason }: Props) {
  const [open, setOpen] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  const router = useRouter();

  const handleOpenChange = (isOpen: boolean) => {
    setOpen(isOpen);
    setError(null);
  };

  const handleConfirm = () => {
    setError(null);
    startTransition(async () => {
      const result = await setFinancialAccountActive(id, !isActive);
      if ("error" in result) {
        setError(result.error);
        return;
      }
      setOpen(false);
      router.refresh();
    });
  };

  if (isActive && blockedReason) {
    return (
      <div className="flex flex-col items-start gap-1">
        <Button variant="outline" size="sm" disabled aria-label={`${name} を停止`}>
          <Pause className="h-4 w-4 mr-1.5" aria-hidden="true" />
          停止
        </Button>
        <p className="max-w-xs text-xs text-muted-foreground">{blockedReason}</p>
      </div>
    );
  }

  return (
    <AlertDialog open={open} onOpenChange={handleOpenChange}>
      <AlertDialogTrigger asChild>
        <Button variant="outline" size="sm" aria-label={isActive ? `${name} を停止` : `${name} を再開`}>
          {isActive ? (
            <Pause className="h-4 w-4 mr-1.5" aria-hidden="true" />
          ) : (
            <Play className="h-4 w-4 mr-1.5" aria-hidden="true" />
          )}
          {isActive ? "停止" : "再開"}
        </Button>
      </AlertDialogTrigger>
      <AlertDialogContent className={DIALOG_WIDTH_CLASS.confirm}>
        <AlertDialogHeader>
          <AlertDialogTitle>
            {isActive ? `「${name}」を停止しますか？` : `「${name}」を再開しますか？`}
          </AlertDialogTitle>
          <AlertDialogDescription>
            {isActive
              ? "停止すると、新しい申請や資金移動でこの財布を選べなくなります。過去の記録と残高の履歴は残り、いつでも再開できます。"
              : "再開すると、新しい申請や資金移動でこの財布を選べるようになります。"}
          </AlertDialogDescription>
        </AlertDialogHeader>
        {error && (
          <p role="alert" className="text-sm text-destructive">
            {error}
          </p>
        )}
        <AlertDialogFooter>
          <AlertDialogCancel disabled={isPending}>キャンセル</AlertDialogCancel>
          <Button onClick={handleConfirm} disabled={isPending}>
            {isPending ? "処理中..." : isActive ? "停止する" : "再開する"}
          </Button>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
