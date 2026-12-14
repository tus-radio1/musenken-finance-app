"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Pencil, Plus, Trash2 } from "lucide-react";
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
import { Textarea } from "@/components/ui/textarea";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import {
  CASH_CURRENCIES,
  JPY_DENOMINATIONS,
  MAX_CASH_NOTE_LENGTH,
  MAX_FOREIGN_ITEMS,
  cashCountInputSchema,
  emptyYen,
  jpyTotal,
  type CashCountRecord,
  type JpyDenominationKey,
  type JpyQuantities,
} from "@/lib/cash-count";
import { formatCurrency } from "@/lib/format";
import { createCashCount, updateCashCount } from "../actions";

type ForeignRowState = { id: number; currency: string; denomination: string; quantity: string };

type FormState = {
  countedOn: string;
  yen: Record<JpyDenominationKey, string>;
  foreign: ForeignRowState[];
  note: string;
};

type Props =
  | { mode: "create"; today: string }
  | { mode: "edit"; record: CashCountRecord };

let nextRowId = 0;
function newRowId(): number {
  nextRowId += 1;
  return nextRowId;
}

function initialState(props: Props): FormState {
  if (props.mode === "create") {
    const yen = Object.fromEntries(
      JPY_DENOMINATIONS.map((d) => [d.key, ""]),
    ) as FormState["yen"];
    return { countedOn: props.today, yen, foreign: [], note: "" };
  }
  const { record } = props;
  const yen = Object.fromEntries(
    JPY_DENOMINATIONS.map((d) => [d.key, String(record.yen[d.key])]),
  ) as FormState["yen"];
  return {
    countedOn: record.countedOn,
    yen,
    foreign: record.foreignItems.map((item) => ({
      id: newRowId(),
      currency: item.currency,
      denomination: String(item.denomination),
      quantity: String(item.quantity),
    })),
    note: record.note ?? "",
  };
}

/** A blank JPY field counts as 0; anything else must be a number (validated by the schema). */
function parseYenField(value: string): number {
  return value.trim() === "" ? 0 : Number(value);
}

/** A blank foreign field is not a number, so the schema reports it. */
function parseForeignField(value: string): number {
  return value.trim() === "" ? Number.NaN : Number(value);
}

function toInput(state: FormState) {
  return {
    countedOn: state.countedOn,
    yen: Object.fromEntries(
      JPY_DENOMINATIONS.map((d) => [d.key, parseYenField(state.yen[d.key])]),
    ),
    foreignItems: state.foreign.map((row) => ({
      currency: row.currency,
      denomination: parseForeignField(row.denomination),
      quantity: parseForeignField(row.quantity),
    })),
    note: state.note,
  };
}

/** Live JPY total; fields that are not valid numbers yet count as 0. */
function liveTotal(yen: FormState["yen"]): number {
  const quantities: JpyQuantities = emptyYen();
  for (const d of JPY_DENOMINATIONS) {
    const value = parseYenField(yen[d.key]);
    quantities[d.key] = Number.isFinite(value) && value > 0 ? value : 0;
  }
  return jpyTotal(quantities);
}

export function CashCountFormDialog(props: Props) {
  const [open, setOpen] = useState(false);
  const [state, setState] = useState<FormState>(() => initialState(props));
  const [error, setError] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  const router = useRouter();
  const isEdit = props.mode === "edit";
  const idPrefix = isEdit ? `cash-edit-${props.record.id}` : "cash-new";

  const handleOpenChange = (isOpen: boolean) => {
    setOpen(isOpen);
    // Every open starts from the saved record (or an empty form), never from a cancelled draft.
    setState(initialState(props));
    setError(null);
  };

  const handleSubmit = () => {
    const input = toInput(state);
    const parsed = cashCountInputSchema.safeParse(input);
    if (!parsed.success) {
      setError(parsed.error.issues[0]?.message ?? "入力内容を確認してください");
      return;
    }
    setError(null);
    startTransition(async () => {
      const result = props.mode === "edit"
        ? await updateCashCount(props.record.id, input)
        : await createCashCount(input);
      if ("error" in result) {
        setError(result.error);
        return;
      }
      setOpen(false);
      router.refresh();
    });
  };

  const updateForeign = (id: number, patch: Partial<ForeignRowState>) =>
    setState((current) => ({
      ...current,
      foreign: current.foreign.map((row) => (row.id === id ? { ...row, ...patch } : row)),
    }));

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      <DialogTrigger asChild>
        {isEdit ? (
          <Button variant="outline" size="sm" aria-label={`${props.record.countedOn} の記録を編集`}>
            <Pencil className="h-4 w-4 mr-1.5" aria-hidden="true" />
            編集
          </Button>
        ) : (
          <Button>
            <Plus className="h-4 w-4 mr-1.5" aria-hidden="true" />
            枚数を登録
          </Button>
        )}
      </DialogTrigger>
      <DialogContent className={`${DIALOG_WIDTH_CLASS.form} max-h-[90vh] overflow-y-auto`}>
        <DialogHeader>
          <DialogTitle>{isEdit ? "金庫の枚数を編集" : "金庫の枚数を登録"}</DialogTitle>
          <DialogDescription>
            金庫にある紙幣・硬貨の枚数を数えた日付ごとに記録します。外貨は日本円の合計に含まれません。
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-6 py-2">
          <div className="space-y-2 sm:max-w-xs">
            <Label htmlFor={`${idPrefix}-date`}>数えた日</Label>
            <Input
              id={`${idPrefix}-date`}
              type="date"
              value={state.countedOn}
              onChange={(e) => setState((s) => ({ ...s, countedOn: e.target.value }))}
            />
          </div>

          <fieldset className="space-y-3">
            <legend className="text-sm font-semibold">日本円</legend>
            <div className="grid gap-3 sm:grid-cols-2">
              {JPY_DENOMINATIONS.map((d) => {
                const quantity = parseYenField(state.yen[d.key]);
                const subtotal = Number.isFinite(quantity) && quantity > 0 ? quantity * d.value : 0;
                return (
                  <div key={d.key} className="flex items-center gap-3">
                    <Label htmlFor={`${idPrefix}-${d.key}`} className="w-20 shrink-0">
                      {d.label}
                    </Label>
                    <Input
                      id={`${idPrefix}-${d.key}`}
                      type="number"
                      inputMode="numeric"
                      min={0}
                      step={1}
                      placeholder="0"
                      className="min-w-0"
                      value={state.yen[d.key]}
                      onChange={(e) =>
                        setState((s) => ({ ...s, yen: { ...s.yen, [d.key]: e.target.value } }))
                      }
                    />
                    <span className="w-24 shrink-0 text-right text-sm text-muted-foreground tabular-nums">
                      {formatCurrency(subtotal)}
                    </span>
                  </div>
                );
              })}
            </div>
            <p className="text-right text-base font-semibold" data-testid="cash-form-jpy-total">
              日本円の合計: {formatCurrency(liveTotal(state.yen))}
            </p>
          </fieldset>

          <fieldset className="space-y-3">
            <legend className="text-sm font-semibold">その他（外貨）</legend>
            {state.foreign.length === 0 && (
              <p className="text-sm text-muted-foreground">外貨がある場合は行を追加してください。</p>
            )}
            {state.foreign.map((row, index) => (
              <div key={row.id} className="grid grid-cols-[1fr_1fr_1fr_auto] items-end gap-2">
                <div className="space-y-1">
                  <Label htmlFor={`${idPrefix}-fc-${row.id}`}>通貨</Label>
                  <Select
                    value={row.currency}
                    onValueChange={(currency) => updateForeign(row.id, { currency })}
                  >
                    <SelectTrigger id={`${idPrefix}-fc-${row.id}`} className="w-full">
                      <SelectValue placeholder="通貨を選択" />
                    </SelectTrigger>
                    <SelectContent>
                      {CASH_CURRENCIES.map((currency) => (
                        <SelectItem key={currency.code} value={currency.code}>
                          {currency.code} {currency.label}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-1">
                  <Label htmlFor={`${idPrefix}-fd-${row.id}`}>金種</Label>
                  <Input
                    id={`${idPrefix}-fd-${row.id}`}
                    type="number"
                    inputMode="decimal"
                    min={0}
                    step="any"
                    placeholder="例: 0.25"
                    value={row.denomination}
                    onChange={(e) => updateForeign(row.id, { denomination: e.target.value })}
                  />
                </div>
                <div className="space-y-1">
                  <Label htmlFor={`${idPrefix}-fq-${row.id}`}>枚数</Label>
                  <Input
                    id={`${idPrefix}-fq-${row.id}`}
                    type="number"
                    inputMode="numeric"
                    min={1}
                    step={1}
                    placeholder="例: 4"
                    value={row.quantity}
                    onChange={(e) => updateForeign(row.id, { quantity: e.target.value })}
                  />
                </div>
                <Button
                  type="button"
                  variant="ghost"
                  size="icon"
                  className="text-destructive hover:text-destructive hover:bg-destructive/10"
                  aria-label={`外貨の${index + 1}行目を削除`}
                  onClick={() =>
                    setState((s) => ({ ...s, foreign: s.foreign.filter((r) => r.id !== row.id) }))
                  }
                >
                  <Trash2 className="h-4 w-4" aria-hidden="true" />
                </Button>
              </div>
            ))}
            <Button
              type="button"
              variant="outline"
              size="sm"
              disabled={state.foreign.length >= MAX_FOREIGN_ITEMS}
              onClick={() =>
                setState((s) => ({
                  ...s,
                  foreign: [...s.foreign, { id: newRowId(), currency: "", denomination: "", quantity: "" }],
                }))
              }
            >
              <Plus className="h-4 w-4 mr-1.5" aria-hidden="true" />
              外貨の行を追加
            </Button>
          </fieldset>

          <div className="space-y-2">
            <Label htmlFor={`${idPrefix}-note`}>備考（任意）</Label>
            <Textarea
              id={`${idPrefix}-note`}
              maxLength={MAX_CASH_NOTE_LENGTH}
              value={state.note}
              onChange={(e) => setState((s) => ({ ...s, note: e.target.value }))}
            />
          </div>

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
