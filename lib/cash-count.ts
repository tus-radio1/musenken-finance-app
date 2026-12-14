/**
 * 金庫の枚数（cash_counts）の純粋ロジック（Issue #267）。
 *
 * 日本円の金種・外貨の通貨一覧・入力スキーマ・合計計算・差額の表現をまとめる。
 * DB 側の CHECK（supabase/migrations/20261220100000_issue267_cash_counts.sql）と
 * 上限値を揃えている。通貨コードの選択肢は、DB が `^[A-Z]{3}$` しか見ないため
 * このファイルだけで増やせる。
 *
 * 外貨の小数は浮動小数点の誤差を避けるため、金額を 1/100 単位の整数（BigInt）で扱う。
 */

import { z } from "zod";
import { formatCurrency } from "@/lib/format";
import type { Json } from "@/lib/database.types";

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

/** Upper bound of one denomination's quantity (JPY) and of one foreign row's quantity. */
export const MAX_CASH_QUANTITY = 100_000;
/** Maximum number of foreign-currency rows in one count. */
export const MAX_FOREIGN_ITEMS = 50;
/** Exclusive upper bound of a foreign denomination. */
export const FOREIGN_DENOMINATION_LIMIT = 1_000_000_000;
export const MAX_CASH_NOTE_LENGTH = 500;

export type JpyDenominationKey =
  | "yen_10000"
  | "yen_5000"
  | "yen_2000"
  | "yen_1000"
  | "yen_500"
  | "yen_100"
  | "yen_50"
  | "yen_10"
  | "yen_5"
  | "yen_1";

export type JpyDenomination = {
  key: JpyDenominationKey;
  value: number;
  kind: "bill" | "coin";
  label: string;
};

/** JPY bills and coins, largest first. */
export const JPY_DENOMINATIONS: readonly JpyDenomination[] = [
  { key: "yen_10000", value: 10000, kind: "bill", label: "1万円札" },
  { key: "yen_5000", value: 5000, kind: "bill", label: "5千円札" },
  { key: "yen_2000", value: 2000, kind: "bill", label: "2千円札" },
  { key: "yen_1000", value: 1000, kind: "bill", label: "千円札" },
  { key: "yen_500", value: 500, kind: "coin", label: "500円玉" },
  { key: "yen_100", value: 100, kind: "coin", label: "100円玉" },
  { key: "yen_50", value: 50, kind: "coin", label: "50円玉" },
  { key: "yen_10", value: 10, kind: "coin", label: "10円玉" },
  { key: "yen_5", value: 5, kind: "coin", label: "5円玉" },
  { key: "yen_1", value: 1, kind: "coin", label: "1円玉" },
];

export type JpyQuantities = Record<JpyDenominationKey, number>;

/** Selectable foreign currencies (ISO 4217 code and Japanese label). */
export const CASH_CURRENCIES = [
  { code: "USD", label: "米ドル" },
  { code: "EUR", label: "ユーロ" },
  { code: "GBP", label: "英ポンド" },
  { code: "CNY", label: "人民元" },
  { code: "KRW", label: "韓国ウォン" },
  { code: "TWD", label: "台湾ドル" },
  { code: "HKD", label: "香港ドル" },
  { code: "AUD", label: "豪ドル" },
  { code: "CAD", label: "カナダドル" },
  { code: "SGD", label: "シンガポールドル" },
  { code: "THB", label: "タイバーツ" },
  { code: "CHF", label: "スイスフラン" },
] as const;

export type CashCurrencyCode = (typeof CASH_CURRENCIES)[number]["code"];

const CURRENCY_CODES = CASH_CURRENCIES.map((currency) => currency.code) as [
  CashCurrencyCode,
  ...CashCurrencyCode[],
];

/** Japanese label of a currency code; unknown codes are shown as-is. */
export function currencyLabel(code: string): string {
  return CASH_CURRENCIES.find((currency) => currency.code === code)?.label ?? code;
}

// ---------------------------------------------------------------------------
// Input schema (form and Server Actions)
// ---------------------------------------------------------------------------

/** Number of decimal places is limited to 2 (checked in hundredths, not with float division). */
function hasAtMostTwoDecimals(value: number): boolean {
  return Math.round(value * 100) / 100 === value;
}

const yenQuantitySchema = z
  .number({ error: "枚数は数字で入力してください" })
  .int("枚数は整数で入力してください")
  .min(0, "枚数は0以上で入力してください")
  .max(MAX_CASH_QUANTITY, `枚数は${MAX_CASH_QUANTITY.toLocaleString("ja-JP")}以下で入力してください`);

const yenSchema = z.object({
  yen_10000: yenQuantitySchema,
  yen_5000: yenQuantitySchema,
  yen_2000: yenQuantitySchema,
  yen_1000: yenQuantitySchema,
  yen_500: yenQuantitySchema,
  yen_100: yenQuantitySchema,
  yen_50: yenQuantitySchema,
  yen_10: yenQuantitySchema,
  yen_5: yenQuantitySchema,
  yen_1: yenQuantitySchema,
});

export const foreignItemSchema = z.object({
  currency: z.enum(CURRENCY_CODES, { error: "通貨を選択してください" }),
  denomination: z
    .number({ error: "金種は数字で入力してください" })
    .positive("金種は0より大きい数で入力してください")
    .lt(FOREIGN_DENOMINATION_LIMIT, "金種が大きすぎます")
    .refine(hasAtMostTwoDecimals, "金種は小数第2位までで入力してください"),
  quantity: z
    .number({ error: "枚数は数字で入力してください" })
    .int("枚数は整数で入力してください")
    .min(1, "外貨の枚数は1以上で入力してください")
    .max(MAX_CASH_QUANTITY, `枚数は${MAX_CASH_QUANTITY.toLocaleString("ja-JP")}以下で入力してください`),
});

/** Count date in YYYY-MM-DD form that is also a real calendar date. */
const countedOnSchema = z.string({ error: "日付を入力してください" }).date("日付の形式が正しくありません");

export const cashCountInputSchema = z.object({
  countedOn: countedOnSchema,
  yen: yenSchema,
  foreignItems: z
    .array(foreignItemSchema)
    .max(MAX_FOREIGN_ITEMS, `外貨は${MAX_FOREIGN_ITEMS}行までです`),
  note: z
    .string()
    .max(MAX_CASH_NOTE_LENGTH, `備考は${MAX_CASH_NOTE_LENGTH}文字以内で入力してください`)
    .nullable()
    .optional()
    .transform((value) => {
      const trimmed = value?.trim() ?? "";
      return trimmed === "" ? null : trimmed;
    }),
});

export type CashCountInput = z.output<typeof cashCountInputSchema>;
export type ForeignItem = z.output<typeof foreignItemSchema>;

// ---------------------------------------------------------------------------
// Records read back from the database
// ---------------------------------------------------------------------------

export type CashCountRecord = {
  id: string;
  countedOn: string;
  yen: JpyQuantities;
  foreignItems: ForeignItem[];
  note: string | null;
  createdAt: string;
  updatedAt: string;
};

/** Reads `foreign_items` defensively; entries the schema rejects are dropped. */
export function parseForeignItems(value: Json): ForeignItem[] {
  if (!Array.isArray(value)) return [];
  return value.flatMap((entry) => {
    const parsed = foreignItemSchema.safeParse(entry);
    return parsed.success ? [parsed.data] : [];
  });
}

// ---------------------------------------------------------------------------
// Totals
// ---------------------------------------------------------------------------

/** Quantity × face value for every denomination, largest first. */
export function jpyBreakdown(
  yen: JpyQuantities,
): Array<JpyDenomination & { quantity: number; subtotal: number }> {
  return JPY_DENOMINATIONS.map((denomination) => ({
    ...denomination,
    quantity: yen[denomination.key],
    subtotal: yen[denomination.key] * denomination.value,
  }));
}

/** JPY total of the bills and coins. Foreign currency is never included. */
export function jpyTotal(yen: JpyQuantities): number {
  return jpyBreakdown(yen).reduce((sum, row) => sum + row.subtotal, 0);
}

export function emptyYen(): JpyQuantities {
  return {
    yen_10000: 0,
    yen_5000: 0,
    yen_2000: 0,
    yen_1000: 0,
    yen_500: 0,
    yen_100: 0,
    yen_50: 0,
    yen_10: 0,
    yen_5: 0,
    yen_1: 0,
  };
}

// The tsconfig target predates BigInt literals, so build the constants.
const ZERO = BigInt(0);
const HUNDRED = BigInt(100);

function toHundredths(amount: number): bigint {
  return BigInt(Math.round(amount * 100));
}

/** Formats an amount in hundredths as `12.50` with grouped thousands. */
function formatHundredths(hundredths: bigint): string {
  const whole = hundredths / HUNDRED;
  const fraction = (hundredths % HUNDRED).toString().padStart(2, "0");
  return `${whole.toLocaleString("en-US")}.${fraction}`;
}

/** Face value × quantity of one foreign row, e.g. `USD 12.50`. */
export function foreignItemTotalText(item: ForeignItem): string {
  return `${item.currency} ${formatHundredths(toHundredths(item.denomination) * BigInt(item.quantity))}`;
}

export type ForeignCurrencyGroup = {
  currency: string;
  /** Total in the currency, formatted with its code, e.g. `USD 12.50`. */
  totalText: string;
  items: ForeignItem[];
};

function currencyOrder(code: string): number {
  const index = CASH_CURRENCIES.findIndex((currency) => currency.code === code);
  return index === -1 ? CASH_CURRENCIES.length : index;
}

/**
 * Groups foreign rows by currency with a per-currency total.
 * Currencies follow the order of CASH_CURRENCIES (others last, alphabetically);
 * rows keep their input order inside a group.
 */
export function foreignTotalsByCurrency(items: readonly ForeignItem[]): ForeignCurrencyGroup[] {
  const groups = new Map<string, { hundredths: bigint; items: ForeignItem[] }>();
  for (const item of items) {
    const group = groups.get(item.currency) ?? { hundredths: ZERO, items: [] };
    group.hundredths += toHundredths(item.denomination) * BigInt(item.quantity);
    group.items.push(item);
    groups.set(item.currency, group);
  }
  return [...groups.entries()]
    .sort(([a], [b]) => currencyOrder(a) - currencyOrder(b) || a.localeCompare(b))
    .map(([currency, group]) => ({
      currency,
      totalText: `${currency} ${formatHundredths(group.hundredths)}`,
      items: group.items,
    }));
}

// ---------------------------------------------------------------------------
// Difference against the ledger
// ---------------------------------------------------------------------------

export type CashDifference = {
  /** counted JPY total − ledger balance */
  amount: number;
  tone: "match" | "over" | "short";
  /** e.g. `実物が ¥1,000 多い` / `実物が ¥1,000 少ない` / `一致` */
  label: string;
};

/** Describes counted − ledger so the sign is never ambiguous. */
export function describeCashDifference(counted: number, ledgerBalance: number): CashDifference {
  const amount = counted - ledgerBalance;
  if (amount === 0) return { amount, tone: "match", label: "一致" };
  if (amount > 0) {
    return { amount, tone: "over", label: `実物が ${formatCurrency(amount)} 多い` };
  }
  return { amount, tone: "short", label: `実物が ${formatCurrency(-amount)} 少ない` };
}
