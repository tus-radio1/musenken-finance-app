/**
 * 出納帳コンポーネント群で共有する型定義。
 */

export type {
  LedgerTransaction,
  LedgerInitialData,
  FinancialAccountInfo,
} from "@/lib/ledger";

export type Team = { id: string; name: string; type: string | null };

export type { LedgerSortKey as SortKey } from "@/lib/ledger-filters";

/** Transaction kind display labels (Japanese) */
export const TRANSACTION_KIND_LABELS: Record<string, string> = {
  income: "収入",
  expense: "支出",
  transfer: "資金移動",
} as const;
