"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Pencil, Plus } from "lucide-react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import {
  FINANCIAL_ACCOUNT_TYPES,
  FINANCIAL_ACCOUNT_TYPE_LABELS,
  MAX_FINANCIAL_ACCOUNT_NAME_LENGTH,
  createFinancialAccountSchema,
  renameFinancialAccountSchema,
} from "@/lib/financial-accounts";
import { createFinancialAccount, renameFinancialAccount } from "../actions";

type Props =
  | { mode: "create" }
  | { mode: "rename"; wallet: { id: string; name: string } };

export function WalletFormDialog(props: Props) {
  const isRename = props.mode === "rename";
  const initialName = props.mode === "rename" ? props.wallet.name : "";
  const [open, setOpen] = useState(false);
  const [name, setName] = useState(initialName);
  const [type, setType] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  const router = useRouter();
  const idPrefix = props.mode === "rename" ? `wallet-rename-${props.wallet.id}` : "wallet-new";

  const handleOpenChange = (isOpen: boolean) => {
    setOpen(isOpen);
    // Every open starts from the saved name (or an empty form), never from a cancelled draft.
    setName(initialName);
    setType("");
    setError(null);
  };

  const handleSubmit = () => {
    const input = props.mode === "rename" ? { name } : { name, type };
    const parsed = (props.mode === "rename" ? renameFinancialAccountSchema : createFinancialAccountSchema)
      .safeParse(input);
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "入力内容を確認してください");
      return;
    }
    setError(null);
    startTransition(async () => {
      const result = props.mode === "rename"
        ? await renameFinancialAccount(props.wallet.id, input)
        : await createFinancialAccount(input);
      if ("error" in result) {
        setError(result.error);
        return;
      }
      setOpen(false);
      router.refresh();
    });
  };

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      <DialogTrigger asChild>
        {props.mode === "rename" ? (
          <Button variant="outline" size="sm" aria-label={`${props.wallet.name} の名前を変更`}>
            <Pencil className="h-4 w-4 mr-1.5" aria-hidden="true" />
            名前を変更
          </Button>
        ) : (
          <Button>
            <Plus className="h-4 w-4 mr-1.5" aria-hidden="true" />
            追加
          </Button>
        )}
      </DialogTrigger>
      <DialogContent className={DIALOG_WIDTH_CLASS.confirm}>
        <DialogHeader>
          <DialogTitle>{isRename ? "財布の名前を変更" : "財布を追加"}</DialogTitle>
          <DialogDescription>
            {isRename
              ? "名前だけを変更します。種別と並び順は変更できません。"
              : "財布は並び順の最後に追加されます。追加後に種別を変更することはできません。"}
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-4 py-2">
          <div className="space-y-2">
            <Label htmlFor={`${idPrefix}-name`}>名前</Label>
            <Input
              id={`${idPrefix}-name`}
              value={name}
              maxLength={MAX_FINANCIAL_ACCOUNT_NAME_LENGTH}
              onChange={(e) => setName(e.target.value)}
            />
          </div>
          {!isRename && (
            <div className="space-y-2">
              <Label htmlFor={`${idPrefix}-type`}>種別</Label>
              <Select value={type} onValueChange={setType}>
                <SelectTrigger id={`${idPrefix}-type`} className="w-full">
                  <SelectValue placeholder="種別を選択" />
                </SelectTrigger>
                <SelectContent>
                  {FINANCIAL_ACCOUNT_TYPES.map((value) => (
                    <SelectItem key={value} value={value}>
                      {FINANCIAL_ACCOUNT_TYPE_LABELS[value]}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          )}
          {error && (
            <p role="alert" className="text-sm text-destructive">
              {error}
            </p>
          )}
        </div>

        <DialogFooter>
          <Button variant="ghost" className="w-full md:w-auto" onClick={() => handleOpenChange(false)}>
            キャンセル
          </Button>
          <Button className="w-full md:w-auto" onClick={handleSubmit} disabled={isPending}>
            {isPending ? "保存中..." : "保存"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
