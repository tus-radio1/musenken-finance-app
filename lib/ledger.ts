/**
 * 出納帳の集計・統合ロジック。
 *
 * 現在は amount の正負のみで income / expense を判定しているが、
 * 将来仕様 (docs/club-wide-ledger-spec.md — 部全体会計・財布別記録) で
 * 以下のフィールドが transactions テーブルに追加される予定:
 *   - transaction_kind: "income" | "expense" | "transfer"
 *   - financial_account_id: 財布 (金庫 / 銀行口座) の外部キー
 *
 * その際は AggregateOptions に渡すだけで既存の呼び出し元を変更せずに
 * フィルタ・集計を拡張できる設計にしている。
 * calculateIncomeTotal / calculateExpenseTotal が拡張の主な接点となる。
 */

// ---------------------------------------------------------------------------
// 型定義
// ---------------------------------------------------------------------------

export type SubsidyLedgerMode = "legacy_virtual" | "linked";

/** Subsidy items linked to one real transaction (Issue #90). */
export type TransactionSubsidyLink = {
  role: "purchase" | "grant";
  items: { id: string; name: string | null; status: string | null; version?: number;
    requested_amount?: number; allocated_amount?: number; confirmed_allocation_total?: string;
    actual_quantity?: number | null; actual_unit_price?: number | null; purchase_note?: string | null }[];
};

export type TransactionRow = {
  id: string;
  version?: number;
  approved_at?: string | null;
  date: string | null;
  amount: number;
  description: string | null;
  accounting_group_id: string | null;
  approval_status: string | null;
  receipt_url: string | null;
  created_by: string | null;
  approved_by: string | null;
  rejected_reason: string | null;
  remarks: string | null;
  is_subsidy?: boolean;
  subsidy_id?: string;
  subsidy_item_id?: string | null;
  financial_account_id?: string | null;
  financial_account_name?: string | null;
  transaction_kind?: string | null;
  transfer_id?: string | null;
  /** Item status of a legacy 未執行 virtual row only. */
  subsidy_status?: string | null;
  /** Link summary of a real subsidy-linked transaction only. */
  subsidy_link?: TransactionSubsidyLink | null;
};

/**
 * 出納帳の表示行。TransactionRow をプロフィール名・領収書URL等で拡張したもの。
 * LedgerView が受け取る初期データの個別行の型として使用する。
 */
export type LedgerTransaction = {
  accounting_group_type?: string | null;
  id: string;
  version?: number;
  approved_at?: string | null;
  date: string | null;
  created_by: string | null;
  created_by_name?: string | null;
  description: string | null;
  amount: number;
  receipt_public_url?: string | null;
  approval_status: string | null;
  approved_by_name?: string | null;
  rejected_reason?: string | null;
  remarks?: string | null;
  is_subsidy?: boolean;
  subsidy_id?: string;
  accounting_group_id?: string | null;
  receipt_url?: string | null;
  approved_by?: string | null;
  financial_account_id?: string | null;
  financial_account_name?: string | null;
  transaction_kind?: string | null;
  transfer_id?: string | null;
  /** Item status of a legacy 未執行 virtual row only. */
  subsidy_status?: string | null;
  /** Link summary of a real subsidy-linked transaction only. */
  subsidy_link?: TransactionSubsidyLink | null;
};

/**
 * fetchLedgerTransactions が成功時に返すデータ構造。
 * LedgerView の initialData props として受け渡す。
 */
export type LedgerInitialData = {
  data: LedgerTransaction[];
  budgetAmount: number;
  carryoverAmount: number;
  /**
   * Club-wide wallet balances (Issue #67). Present only for the club group;
   * `null` when the read failed, so the UI can say so instead of showing 0.
   */
  walletBalances?: WalletBalance[] | null;
};

export type SubsidyItemData = {
  id: string;
  name: string;
  requested_amount: number;
  approved_amount: number | null;
  actual_amount: number | null;
  created_at: string;
  applicant_id: string;
  receipt_date: string | null;
  status: string;
  accounting_group_id?: string | null;
  /** Missing or any value other than "linked" means legacy virtual rows. */
  ledger_mode?: SubsidyLedgerMode | null;
};

export { synthesizeLedgerRows } from "@/lib/ledger-subsidy";

// ---------------------------------------------------------------------------
// 集計ヘルパー
//
// 将来 transaction_kind (income / expense / transfer) や
// financial_account_id によるフィルタが追加されても、options を拡張するだけで
// 呼び出し元を変更せずに済むシグネチャ設計にしている。
// 現時点では amount の正負のみで income / expense を判定する。
// ---------------------------------------------------------------------------

/**
 * 集計オプション。
 *
 * 将来仕様で transaction_kind / financial_account_id フィルタが必要になった際に
 * このオプションを拡張する。既存呼び出し側は変更不要。
 */
export type AggregateOptions = {
  /** true にすると transfer 種別の行を集計から除外する（将来用。現在は未使用） */
  excludeTransfers?: boolean;
  /** 指定された financial_account_id の行のみを集計対象とする（将来用。現在は未使用） */
  financialAccountId?: string;
};

type AmountLike = {
  amount: number;
  transaction_kind?: string | null;
  financial_account_id?: string | null;
  approval_status?: string | null;
  subsidy_link?: Pick<TransactionSubsidyLink, "role"> | null;
};

/**
 * A subsidy grant counts as income only once it is received (Issue #90):
 * the 算定額 must not reduce the remaining budget before it arrives.
 */
export function isUncountedSubsidyGrant(row: AmountLike): boolean {
  return (
    row.subsidy_link?.role === "grant" && row.approval_status !== "received"
  );
}

/**
 * 集計対象の行を options に基づいてフィルタリングする内部ヘルパー。
 */
function filterForAggregation<T extends AmountLike>(
  rows: readonly T[],
  options?: AggregateOptions,
): T[] {
  let result = rows.filter((r) => !isUncountedSubsidyGrant(r));
  if (options?.excludeTransfers) {
    result = result.filter((r) => r.transaction_kind !== "transfer");
  }
  if (options?.financialAccountId) {
    const id = options.financialAccountId;
    result = result.filter((r) => r.financial_account_id === id);
  }
  return result;
}

/**
 * 収入合計を計算する。amount >= 0 の行を合算する。
 */
export function calculateIncomeTotal(
  rows: readonly AmountLike[],
  options?: AggregateOptions,
): number {
  const filtered = filterForAggregation(rows, options);
  return filtered.reduce((sum, r) => {
    const amt = Number(r.amount) || 0;
    return amt >= 0 ? sum + amt : sum;
  }, 0);
}

/**
 * 支出合計を計算する。amount < 0 の行を絶対値で合算する。
 */
export function calculateExpenseTotal(
  rows: readonly AmountLike[],
  options?: AggregateOptions,
): number {
  const filtered = filterForAggregation(rows, options);
  return filtered.reduce((sum, r) => {
    const amt = Number(r.amount) || 0;
    return amt < 0 ? sum + Math.abs(amt) : sum;
  }, 0);
}

/**
 * 収入・支出の合計と予算残高をまとめて返す。
 * LedgerView のサマリーカードで使用する。
 */
export function calculateLedgerTotals(
  rows: readonly AmountLike[],
  budgetAmount: number,
  carryoverAmount: number,
  options?: AggregateOptions,
): { income: number; expense: number; budgetRemaining: number } {
  const income = calculateIncomeTotal(rows, options);
  const expense = calculateExpenseTotal(rows, options);
  const budgetRemaining =
    (Number(budgetAmount) || 0) +
    (Number(carryoverAmount) || 0) +
    income -
    expense;
  return { income, expense, budgetRemaining };
}

// ---------------------------------------------------------------------------
// Club-wide ledger summary helpers
// ---------------------------------------------------------------------------

export type FinancialAccountInfo = {
  id: string;
  name: string;
};

export type ClubLedgerSummary = {
  income: number;
  expense: number;
  balance: number;
  transferTotal: number;
};

/**
 * Calculate the club-wide ledger summary from the selected fiscal year's
 * club-group rows.
 *
 * - income/expense: only approved, non-transfer rows in the current fiscal year
 * - transferTotal: sum of absolute positive amounts of approved transfer rows
 *   in the current fiscal year
 *
 * Wallet balances are not derived here: they span every group and every year
 * up to the selected one, so they come from the `get_wallet_balances` RPC
 * (Issue #67; see `readWalletBalances` in lib/ledger-data.ts).
 */
export function calculateClubLedgerSummary(
  currentYearRows: readonly AmountLike[],
): ClubLedgerSummary {
  // Income/expense: exclude transfers, only approved rows
  const nonTransferApproved = currentYearRows.filter(
    (r) =>
      r.transaction_kind !== "transfer" &&
      r.approval_status !== "rejected" &&
      r.approval_status !== "pending",
  );
  const income = calculateIncomeTotal(nonTransferApproved);
  const expense = calculateExpenseTotal(nonTransferApproved);
  const balance = income - expense;

  // Transfer total for current year: sum of positive approved transfer amounts
  const transferTotal = currentYearRows
    .filter(
      (r) =>
        r.transaction_kind === "transfer" &&
        r.amount > 0 &&
        r.approval_status !== "rejected" &&
        r.approval_status !== "pending",
    )
    .reduce((sum, r) => sum + r.amount, 0);

  return { income, expense, balance, transferTotal };
}

/** One wallet's balance as returned by the `get_wallet_balances` RPC. */
export type WalletBalance = {
  id: string;
  name: string;
  is_active: boolean;
  balance: number;
};

export type WalletBalanceDisplay = {
  /** Wallet cards to render, in RPC (display_order) order. */
  wallets: WalletBalance[];
  /** 合計残高: the sum of every wallet's balance, inactive ones included. */
  total: number;
};

/**
 * Choose the wallet cards and the total for the club-wide summary.
 *
 * Active wallets are always shown. An inactive wallet is shown only while it
 * still holds a nonzero balance, so money left in a retired wallet stays
 * visible; a retired empty wallet is hidden (it adds 0 to the total anyway).
 * The total always covers every wallet.
 */
export function selectWalletBalancesForDisplay(
  balances: readonly WalletBalance[],
): WalletBalanceDisplay {
  const wallets = balances.filter((w) => w.is_active || w.balance !== 0);
  const total = balances.reduce((sum, w) => sum + w.balance, 0);
  return { wallets, total };
}
