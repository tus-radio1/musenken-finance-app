/**
 * 財布（financial_accounts）管理の純粋ロジック（Issue #81）。
 *
 * 入力スキーマ・種別ラベル・既定の金庫の判定・停止できない理由の判定をまとめる。
 * DB 側のルールは supabase/migrations/20261223100000_issue81_wallet_management.sql にあり、
 * このファイルの判定は画面の案内用で、最終的な判断は常にデータベースが行う。
 */

import { z } from "zod";

export const FINANCIAL_ACCOUNT_TYPES = ["cash", "bank", "other"] as const;
export type FinancialAccountType = (typeof FINANCIAL_ACCOUNT_TYPES)[number];

export const FINANCIAL_ACCOUNT_TYPE_LABELS: Record<FinancialAccountType, string> = {
  cash: "金庫",
  bank: "銀行口座",
  other: "その他",
};

/** Label of a stored type; an unknown value is shown as it is. */
export function financialAccountTypeLabel(type: string): string {
  return type in FINANCIAL_ACCOUNT_TYPE_LABELS
    ? FINANCIAL_ACCOUNT_TYPE_LABELS[type as FinancialAccountType]
    : type;
}

/** Same bound as financial_accounts_name_check. */
export const MAX_FINANCIAL_ACCOUNT_NAME_LENGTH = 50;

export const financialAccountNameSchema = z
  .string({ error: "名前を入力してください" })
  .trim()
  .min(1, "名前を入力してください")
  .max(MAX_FINANCIAL_ACCOUNT_NAME_LENGTH, `名前は${MAX_FINANCIAL_ACCOUNT_NAME_LENGTH}文字以内で入力してください`);

export const createFinancialAccountSchema = z.object({
  name: financialAccountNameSchema,
  type: z.enum(FINANCIAL_ACCOUNT_TYPES, { error: "種別を選んでください" }),
});
export type CreateFinancialAccountInput = z.output<typeof createFinancialAccountSchema>;

export const renameFinancialAccountSchema = z.object({
  name: financialAccountNameSchema,
});
export type RenameFinancialAccountInput = z.output<typeof renameFinancialAccountSchema>;

/** Messages raised by private.guard_financial_accounts_write() (SQLSTATE 23514). */
export const FINANCIAL_ACCOUNT_DB_MESSAGES = {
  lastActiveCash: "financial_accounts: last active cash wallet",
  nonzeroBalance: "financial_accounts: nonzero balance",
  immutableColumn: "financial_accounts: immutable column",
  deleteNotAllowed: "financial_accounts: delete not allowed",
} as const;

export type ManagedWallet = {
  id: string;
  name: string;
  type: string;
  is_active: boolean;
  display_order: number;
};

/**
 * The default cash wallet: the active cash wallet with the lowest
 * (display_order, id). Applicants' expenses are recorded there; this mirrors
 * private.transaction_wallet_guard_state and getDefaultCashWalletId.
 */
export function findDefaultCashWalletId(wallets: readonly ManagedWallet[]): string | null {
  let best: ManagedWallet | null = null;
  for (const wallet of wallets) {
    if (wallet.type !== "cash" || !wallet.is_active) continue;
    if (
      best === null ||
      wallet.display_order < best.display_order ||
      (wallet.display_order === best.display_order && wallet.id < best.id)
    ) {
      best = wallet;
    }
  }
  return best?.id ?? null;
}

export type DeactivationBlock = "last_active_cash" | "nonzero_balance";

export const DEACTIVATION_BLOCK_HINTS: Record<DeactivationBlock, string> = {
  last_active_cash: "有効な金庫が 1 つもなくなるため、停止できません。先に別の金庫を追加してください。",
  nonzero_balance: "残高が 0 円ではないため、停止できません。先に資金移動で別の財布へ移してください。",
};

/**
 * Why the wallet cannot be deactivated, or null when the app expects it to
 * work. A balance that could not be read (null) never blocks: the database
 * decides.
 */
export function deactivationBlock(
  wallet: ManagedWallet,
  wallets: readonly ManagedWallet[],
  balance: number | null,
): DeactivationBlock | null {
  if (!wallet.is_active) return null;
  if (
    wallet.type === "cash" &&
    !wallets.some((other) => other.id !== wallet.id && other.type === "cash" && other.is_active)
  ) {
    return "last_active_cash";
  }
  if (balance !== null && balance !== 0) return "nonzero_balance";
  return null;
}
