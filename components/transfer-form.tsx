"use client";

/**
 * Transfer form dialog for creating and editing fund transfers between
 * financial accounts. Create inserts two transaction rows atomically via the
 * create_transfer RPC; edit updates both legs via update_transfer.
 */

import { useState } from "react";
import { useForm } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { z } from "zod";
import { CalendarIcon, Loader2 } from "lucide-react";
import { format } from "date-fns";
import { ja } from "date-fns/locale";
import { useRouter } from "next/navigation";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";

import { Button } from "@/components/ui/button";
import {
  Form,
  FormControl,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
} from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Calendar } from "@/components/ui/calendar";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import { toast } from "sonner";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";

import { transferFormSchema } from "@/lib/schema";
import { parseDateInputValue, parseDateOnly } from "@/lib/date";
import { formatDateForDatabase } from "@/lib/date";
import {
  createTransfer,
  updateTransfer,
} from "@/app/(authenticated)/ledger/actions";

type FinancialAccount = {
  id: string;
  name: string;
};

/** Values of an existing transfer, with the versions both legs had when read. */
export type TransferFormInitialData = {
  transferId: string;
  expectedFromVersion: number;
  expectedToVersion: number;
  date: string;
  amount: number;
  fromAccountId: string;
  toAccountId: string;
  description: string;
  remarks: string | null;
};

type Props = {
  financialAccounts: FinancialAccount[];
  triggerButton?: React.ReactNode;
  mode?: "create" | "edit";
  /** Required in edit mode. */
  initialData?: TransferFormInitialData;
  /** Controlled open state (edit mode is opened from a row menu). */
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
};

type TransferFormInputValues = z.input<typeof transferFormSchema>;
type TransferFormOutputValues = z.output<typeof transferFormSchema>;

function TransferFormInner({
  financialAccounts,
  initialData: initialDataProp,
  onClose,
}: {
  financialAccounts: FinancialAccount[];
  initialData?: TransferFormInitialData;
  onClose: () => void;
}) {
  const router = useRouter();
  // The versions the user saw when opening the form stay fixed, so a stale
  // edit is rejected instead of silently overwriting a newer change.
  const [initialData] = useState(initialDataProp);
  const isEdit = !!initialData;

  const form = useForm<TransferFormInputValues, unknown, TransferFormOutputValues>({
    resolver: zodResolver(transferFormSchema),
    defaultValues: initialData
      ? {
          date: parseDateOnly(initialData.date),
          amount: initialData.amount,
          from_account_id: initialData.fromAccountId,
          to_account_id: initialData.toAccountId,
          description: initialData.description,
          remarks: initialData.remarks ?? "",
        }
      : {
          date: new Date(),
          amount: 0,
          from_account_id: "",
          to_account_id: "",
          description: "",
          remarks: "",
        },
  });

  async function onSubmit(values: TransferFormOutputValues) {
    try {
      const common = {
        date: formatDateForDatabase(values.date),
        amount: values.amount,
        fromAccountId: values.from_account_id,
        toAccountId: values.to_account_id,
        description: values.description,
        remarks: values.remarks ?? null,
      };
      const result = initialData
        ? await updateTransfer({
            ...common,
            transferId: initialData.transferId,
            expectedFromVersion: initialData.expectedFromVersion,
            expectedToVersion: initialData.expectedToVersion,
          })
        : await createTransfer({
            ...common,
            receiptUrl: values.receipt_url ?? null,
          });

      if ("error" in result) {
        toast.error(result.error);
        if (
          "errorKey" in result
          && (result.errorKey === "transfer_conflict" || result.errorKey === "transfer_not_found")
        ) {
          // Another change won or the transfer is gone: reload and let the user reopen the form.
          onClose();
          window.dispatchEvent(new Event("ledger-refresh"));
          router.refresh();
        }
        return;
      }

      toast.success(isEdit ? "資金移動を更新しました" : "資金移動を登録しました");
      form.reset();
      onClose();
      window.dispatchEvent(new Event("ledger-refresh"));
      router.refresh();
    } catch (error) {
      console.error("Transfer submit error:", error);
      toast.error("予期せぬエラーが発生しました");
    }
  }

  return (
    <Form {...form}>
      <form onSubmit={form.handleSubmit(onSubmit)} className="grid gap-4 md:grid-cols-2">
        {/* Date */}
        <FormField
          control={form.control}
          name="date"
          render={({ field }) => (
            <FormItem className="flex flex-col md:col-span-2">
              <FormLabel>日付</FormLabel>
              <div className="flex gap-2 items-center">
                <FormControl>
                  <Input
                    type="text"
                    placeholder="2024/01/01"
                    value={
                      field.value ? format(field.value, "yyyy/MM/dd") : ""
                    }
                    onChange={(e) => {
                      const parsed = parseDateInputValue(e.target.value);
                      if (parsed) {
                        field.onChange(parsed);
                      }
                    }}
                    className="w-[140px]"
                  />
                </FormControl>
                <Popover>
                  <PopoverTrigger asChild>
                    <Button variant="outline" size="icon" aria-label="日付を選択">
                      <CalendarIcon className="h-4 w-4" aria-hidden="true" />
                    </Button>
                  </PopoverTrigger>
                  <PopoverContent className="w-auto p-0" align="start">
                    <Calendar
                      mode="single"
                      selected={field.value}
                      onSelect={field.onChange}
                      disabled={(date) =>
                        date > new Date() || date < new Date("1900-01-01")
                      }
                      locale={ja}
                      autoFocus
                    />
                  </PopoverContent>
                </Popover>
              </div>
              <FormMessage />
            </FormItem>
          )}
        />

        {/* From / To accounts */}
        <div className="grid gap-4 md:grid-cols-2 md:col-span-2">
          <FormField
            control={form.control}
            name="from_account_id"
            render={({ field }) => (
              <FormItem>
                <FormLabel>移動元財布</FormLabel>
                <Select
                  onValueChange={field.onChange}
                  defaultValue={field.value}
                >
                  <FormControl>
                    <SelectTrigger>
                      <SelectValue placeholder="選択" />
                    </SelectTrigger>
                  </FormControl>
                  <SelectContent>
                    {financialAccounts.map((fa) => (
                      <SelectItem key={fa.id} value={fa.id}>
                        {fa.name}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                <FormMessage />
              </FormItem>
            )}
          />

          <FormField
            control={form.control}
            name="to_account_id"
            render={({ field }) => (
              <FormItem>
                <FormLabel>移動先財布</FormLabel>
                <Select
                  onValueChange={field.onChange}
                  defaultValue={field.value}
                >
                  <FormControl>
                    <SelectTrigger>
                      <SelectValue placeholder="選択" />
                    </SelectTrigger>
                  </FormControl>
                  <SelectContent>
                    {financialAccounts.map((fa) => (
                      <SelectItem key={fa.id} value={fa.id}>
                        {fa.name}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                <FormMessage />
              </FormItem>
            )}
          />
        </div>

        {/* Amount */}
        <FormField
          control={form.control}
          name="amount"
          render={({ field }) => (
            <FormItem>
              <FormLabel>金額 (円)</FormLabel>
              <FormControl>
                <Input
                  type="number"
                  placeholder="10000"
                  {...field}
                  value={
                    typeof field.value === "number" ||
                    typeof field.value === "string"
                      ? field.value
                      : ""
                  }
                />
              </FormControl>
              <FormMessage />
            </FormItem>
          )}
        />

        {/* Description */}
        <FormField
          control={form.control}
          name="description"
          render={({ field }) => (
            <FormItem>
              <FormLabel>摘要</FormLabel>
              <FormControl>
                <Input
                  placeholder="例: 銀行口座から金庫へ移動"
                  {...field}
                />
              </FormControl>
              <FormMessage />
            </FormItem>
          )}
        />

        {/* Remarks */}
        <FormField
          control={form.control}
          name="remarks"
          render={({ field }) => (
            <FormItem>
              <FormLabel>備考 (任意)</FormLabel>
              <FormControl>
                <Input
                  placeholder="追加のメモ"
                  {...field}
                  value={field.value || ""}
                />
              </FormControl>
              <FormMessage />
            </FormItem>
          )}
        />

        <DialogFooter className="md:col-span-2">
          <Button type="button" variant="outline" onClick={onClose} disabled={form.formState.isSubmitting}>
            キャンセル
          </Button>
          <Button
            type="submit"
            className="w-full md:w-auto"
            disabled={form.formState.isSubmitting}
          >
            {form.formState.isSubmitting && (
              <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" />
            )}
            {isEdit ? "資金移動を更新" : "資金移動を登録"}
          </Button>
        </DialogFooter>
      </form>
    </Form>
  );
}

export function TransferForm({
  financialAccounts,
  triggerButton,
  mode = "create",
  initialData,
  open: openProp,
  onOpenChange,
}: Props) {
  const [openState, setOpenState] = useState(false);
  const [formKey, setFormKey] = useState(0);
  const isEdit = mode === "edit";
  const open = openProp ?? openState;

  const handleOpenChange = (next: boolean) => {
    if (next) {
      setFormKey((k) => k + 1);
    }
    setOpenState(next);
    onOpenChange?.(next);
  };

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      {!isEdit && (
        <DialogTrigger asChild>
          {triggerButton || (
            <Button variant="outline">資金移動</Button>
          )}
        </DialogTrigger>
      )}
      <DialogContent className={`${DIALOG_WIDTH_CLASS.form} max-h-[90vh] overflow-y-auto`}>
        <DialogHeader>
          <DialogTitle>{isEdit ? "資金移動の編集" : "資金移動の登録"}</DialogTitle>
          <DialogDescription>
            {isEdit
              ? "移動元・移動先の2件をまとめて更新します。申請者・承認者・承認状況は変わりません。"
              : "金庫と銀行口座間の資金移動を記録します。登録時に承認されます。"}
          </DialogDescription>
        </DialogHeader>

        {open && (!isEdit || initialData) && (
          <TransferFormInner
            key={formKey}
            financialAccounts={financialAccounts}
            initialData={isEdit ? initialData : undefined}
            onClose={() => handleOpenChange(false)}
          />
        )}
      </DialogContent>
    </Dialog>
  );
}
