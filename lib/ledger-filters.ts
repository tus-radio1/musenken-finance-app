/**
 * 出納帳の絞り込み・並び替え・表示する会計グループの決め方。
 *
 * 条件は URL のクエリで持つ。ここには URL の読み取りスキーマと、React に依存しない
 * 純粋な判定だけを置く。行の絞り込みは画面内 (クライアント) で行う。
 */

import { z } from "zod";
import { nextSortState, type SortState } from "@/lib/filter-params";
import type { LedgerInitialData, LedgerTransaction } from "@/lib/ledger";
import { getStatusOptions } from "@/lib/status-display";

/** 「すべて」を表す値。既定値が空でないので、URL からは外れる */
export const LEDGER_FILTER_ALL = "all";

export const LEDGER_SORT_KEYS = [
  "date",
  "created_by_name",
  "description",
  "amount",
  "approval_status",
  "approved_by_name",
] as const;
export type LedgerSortKey = (typeof LEDGER_SORT_KEYS)[number];

export const LEDGER_KIND_VALUES = ["income", "expense", "transfer"] as const;

const STATUS_VALUES: readonly string[] = getStatusOptions("transaction").map(
  ({ value }) => value,
);

/** 候補にない値は「すべて」に戻す */
const oneOfOrAll = (allowed: readonly string[]) =>
  z
    .string()
    .refine((value) => allowed.includes(value))
    .catch(LEDGER_FILTER_ALL);

export const ledgerFilterParamsSchema = z.object({
  /** 検索語 (日付・申請者・概要・金額・承認者) */
  q: z.string().catch(""),
  status: oneOfOrAll(STATUS_VALUES),
  /** 財布の id。部全体会計だけで使う */
  wallet: z.string().catch(LEDGER_FILTER_ALL),
  /** 取引の種別。部全体会計だけで使う */
  kind: oneOfOrAll(LEDGER_KIND_VALUES),
  /** 表示する会計グループの id。正しいかどうかはサーバーが決める */
  group: z.string().catch(""),
  sort: z.enum(LEDGER_SORT_KEYS).optional().catch(undefined),
  dir: z.enum(["asc", "desc"]).catch("asc"),
});

export type LedgerFilterParams = z.output<typeof ledgerFilterParamsSchema>;

/** 「条件をクリア」で戻すキー。グループと並び順は条件ではないので残す */
export const LEDGER_FILTER_KEYS = ["q", "status", "wallet", "kind"] as const;

/**
 * 実際に効かせる条件。財布と種別は部全体会計の画面にしか欄がないので、
 * ほかのグループでは外す (見えない欄の条件で行が消えないようにする)。
 * 一覧にない財布の id も「すべて」に戻す。
 */
export function effectiveLedgerFilters(
  filters: LedgerFilterParams,
  context: { clubWide: boolean; walletIds: readonly string[] },
): LedgerFilterParams {
  if (!context.clubWide) {
    return { ...filters, wallet: LEDGER_FILTER_ALL, kind: LEDGER_FILTER_ALL };
  }
  return context.walletIds.includes(filters.wallet)
    ? filters
    : { ...filters, wallet: LEDGER_FILTER_ALL };
}

export function hasActiveLedgerFilter(filters: LedgerFilterParams): boolean {
  return (
    filters.q.trim() !== "" ||
    filters.status !== LEDGER_FILTER_ALL ||
    filters.wallet !== LEDGER_FILTER_ALL ||
    filters.kind !== LEDGER_FILTER_ALL
  );
}

function matchesQuery(row: LedgerTransaction, query: string): boolean {
  return (
    (!!row.date && row.date.includes(query)) ||
    (!!row.created_by_name && row.created_by_name.toLowerCase().includes(query)) ||
    (!!row.description && row.description.toLowerCase().includes(query)) ||
    String(row.amount).includes(query) ||
    (!!row.approved_by_name && row.approved_by_name.toLowerCase().includes(query))
  );
}

export function filterLedgerRows(
  rows: readonly LedgerTransaction[],
  filters: LedgerFilterParams,
): LedgerTransaction[] {
  const query = filters.q.trim().toLowerCase();
  return rows.filter((row) => {
    if (query && !matchesQuery(row, query)) return false;
    if (
      filters.status !== LEDGER_FILTER_ALL &&
      row.approval_status !== filters.status
    ) {
      return false;
    }
    if (
      filters.wallet !== LEDGER_FILTER_ALL &&
      row.financial_account_id !== filters.wallet
    ) {
      return false;
    }
    if (
      filters.kind !== LEDGER_FILTER_ALL &&
      row.transaction_kind !== filters.kind
    ) {
      return false;
    }
    return true;
  });
}

export function ledgerSortState(
  filters: LedgerFilterParams,
): SortState<LedgerSortKey> {
  return filters.sort ? { key: filters.sort, direction: filters.dir } : null;
}

function sortValue(row: LedgerTransaction, key: LedgerSortKey): string | number {
  switch (key) {
    case "date":
      return row.date || "";
    case "created_by_name":
      return (row.created_by_name || "").toLowerCase();
    case "description":
      return (row.description || "").toLowerCase();
    case "amount":
      return Number(row.amount) || 0;
    case "approval_status":
      return row.approval_status || "";
    case "approved_by_name":
      return (row.approved_by_name || "").toLowerCase();
  }
}

export function sortLedgerRows(
  rows: readonly LedgerTransaction[],
  sort: SortState<LedgerSortKey>,
): LedgerTransaction[] {
  if (!sort) return [...rows];
  const sign = sort.direction === "asc" ? 1 : -1;
  return [...rows].sort((a, b) => {
    const va = sortValue(a, sort.key);
    const vb = sortValue(b, sort.key);
    if (va < vb) return -sign;
    if (va > vb) return sign;
    return 0;
  });
}

/** 見出しクリックで次の並び替え状態を URL の値にする (昇順 → 降順 → 解除) */
export function nextLedgerSortPatch(
  filters: LedgerFilterParams,
  key: LedgerSortKey,
): { sort: LedgerSortKey | undefined; dir: "asc" | "desc" } {
  const next = nextSortState(ledgerSortState(filters), key);
  return { sort: next?.key, dir: next?.direction ?? "asc" };
}

/**
 * 出納帳で開く会計グループを決める。
 * `requested` (URL の group) が表示できるグループにあればそれを使い、空・不正・
 * 見えないグループ・その年度にないグループは、既定の先頭グループに戻す。
 */
export function resolveLedgerGroupId(
  teams: readonly { id: string }[],
  requested: string | readonly string[] | undefined,
): string | undefined {
  const candidate = Array.isArray(requested) ? requested[0] : requested;
  if (typeof candidate === "string" && teams.some((team) => team.id === candidate)) {
    return candidate;
  }
  return teams[0]?.id;
}

/** サーバーが取得した初期データと、それがどのグループ・年度のものか */
export type LedgerPageData = LedgerInitialData & {
  groupId: string;
  fyYear: number | undefined;
};

/**
 * 初期データを画面の最初の表示に使えるか。いまのグループと年度の両方が一致するときだけ使う。
 * 履歴の戻る操作などで、URL と別のグループ・年度の初期データが残っていても使わない。
 */
export function usableInitialData(
  data: LedgerPageData | null | undefined,
  groupId: string | undefined,
  fyYear: number | undefined,
): LedgerInitialData | null {
  if (!data || groupId === undefined) return null;
  return data.groupId === groupId && data.fyYear === fyYear ? data : null;
}
