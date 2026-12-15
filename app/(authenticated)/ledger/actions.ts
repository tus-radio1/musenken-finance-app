"use server";

/**
 * 出納帳データ取得の Server Action。
 *
 * 権限モデル（lib/roles/permissions.ts の canViewGroup）:
 *   - 部全体会計（type = club）: 管理者・会計・部長・副部長（後者は閲覧のみ）
 *   - それ以外: 管理者・会計・部長・副部長は全グループ、一般部員は
 *     type が general / 未設定のグループと自分が所属するグループのみ
 */

import {
  fetchLedgerTransactionsSchema,
  fetchWalletBalancesSchema,
  createTransferSchema,
  updateTransferSchema,
  deleteTransferSchema,
  validateInput,
} from "@/lib/validations";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { revalidatePath } from "next/cache";
import {
  canCreateClubTransaction,
  canViewClubLedger,
  isAdminOrAccounting,
  isTier7,
} from "@/lib/roles/permissions";
import { readLedgerTransactions, readWalletBalances } from "@/lib/ledger-data";
import { captureError, reportError } from "@/lib/report-error";
import { receiptAttachmentErrorMessage } from "@/lib/receipt-attachment-errors";

// Raised by the transfer RPCs when no fiscal year covers the date (Issue #66).
const TRANSFER_NO_FISCAL_YEAR_MESSAGE = "No fiscal year covers the transfer date";
// Stable messages of the transfer RPCs (Issue #71).
const TRANSFER_PAST_YEAR_MESSAGE = "transfer_past_fiscal_year";
const TRANSFER_INACTIVE_WALLET_MESSAGE = "Transfer wallet must be active";
const TRANSFER_CONFLICT_MESSAGES = ["transfer_conflict", "transfer_inconsistent"];
const TRANSFER_NOT_FOUND_CODE = "P0002";
// P0002 is also raised when the 会計 system user profile is missing.
const TRANSFER_NO_ACCOUNTING_USER_MESSAGE = "Accounting system user not configured";

const TRANSFER_ERROR_NO_FISCAL_YEAR = "取引日に対応する会計年度がありません";
const TRANSFER_ERROR_PAST_YEAR = "過年度の資金移動を変更できるのは管理者のみです";
const TRANSFER_ERROR_PAST_YEAR_CREATE = "過年度の資金移動を登録できるのは管理者のみです";
const TRANSFER_ERROR_INACTIVE_WALLET = "有効な財布を選択してください";
const TRANSFER_ERROR_CONFLICT = "他の操作で更新されています。再読み込みしてください";
const TRANSFER_ERROR_NOT_FOUND = "対象のデータが見つかりません";
const TRANSFER_ERROR_NO_ACCOUNTING_USER = "会計アカウントが設定されていません。管理者に連絡してください。";

type TransferRpcError = { message: string; code?: string };
type TransferActionError = {
  error: string;
  errorKey?: "transfer_conflict" | "transfer_not_found";
};

/**
 * Maps a transfer RPC failure to a Japanese message, or null when unknown.
 * `operation` picks the wording of the past-fiscal-year refusal.
 */
function mapTransferRpcError(
  error: TransferRpcError,
  operation: "create" | "change",
): TransferActionError | null {
  if (error.message === TRANSFER_NO_FISCAL_YEAR_MESSAGE) return { error: TRANSFER_ERROR_NO_FISCAL_YEAR };
  if (error.message === TRANSFER_PAST_YEAR_MESSAGE) {
    return {
      error: operation === "create" ? TRANSFER_ERROR_PAST_YEAR_CREATE : TRANSFER_ERROR_PAST_YEAR,
    };
  }
  if (error.message === TRANSFER_INACTIVE_WALLET_MESSAGE) return { error: TRANSFER_ERROR_INACTIVE_WALLET };
  // The caller's copy of the transfer is stale: the form closes and reloads.
  if (TRANSFER_CONFLICT_MESSAGES.includes(error.message)) {
    return { error: TRANSFER_ERROR_CONFLICT, errorKey: "transfer_conflict" };
  }
  if (error.message === TRANSFER_NO_ACCOUNTING_USER_MESSAGE) {
    return { error: TRANSFER_ERROR_NO_ACCOUNTING_USER };
  }
  // The transfer is gone: the form closes and reloads, like a conflict.
  if (error.code === TRANSFER_NOT_FOUND_CODE) {
    return { error: TRANSFER_ERROR_NOT_FOUND, errorKey: "transfer_not_found" };
  }
  return null;
}

export async function fetchLedgerTransactions(params: {
  accountingGroupId: string;
  fyYear?: number;
}) {
  const validation = validateInput(fetchLedgerTransactionsSchema, params);
  if (!validation.success) {
    return { error: "入力データが不正です" as const };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "アクセス権限がありません" as const };
  const auth = authResult.context;
  const access = authResult.access;

  return readLedgerTransactions(auth, access, params);
}

/**
 * Club-wide wallet balances alone (Issue #194). The club ledger refreshes them
 * when a transaction of any group changes, without reloading the whole ledger.
 */
export async function fetchWalletBalances(params: { fyYear?: number }) {
  const validation = validateInput(fetchWalletBalancesSchema, params);
  if (!validation.success) {
    return { error: "入力データが不正です" as const };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canViewClubLedger(authResult.access)) {
    return { error: "アクセス権限がありません" as const };
  }

  const walletBalances = await readWalletBalances(
    authResult.context.supabase,
    params.fyYear,
  );
  if (walletBalances === null) {
    return { error: "データの取得に失敗しました" as const };
  }
  return { walletBalances };
}

/**
 * Fetch active financial accounts for form selectors.
 */
export async function fetchFinancialAccounts() {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "財布データの取得権限がありません" as const };
  const auth = authResult.context;

  const { data, error } = await auth.supabase
    .from("financial_accounts")
    .select("id, name, type, is_active, display_order")
    .eq("is_active", true)
    .order("display_order");

  if (error) {
    reportError(error, "fetchFinancialAccounts Error");
    return { error: "財布データの取得に失敗しました" as const };
  }

  return { data: data || [] };
}

/**
 * Create a fund transfer (資金移動) between two financial accounts.
 * Atomically inserts 2 transaction rows via the create_transfer RPC.
 * Only accounting staff and admins can create transfers.
 */
export async function createTransfer(params: {
  date: string;
  amount: number;
  fromAccountId: string;
  toAccountId: string;
  description: string;
  receiptUrl?: string | null;
  remarks?: string | null;
}) {
  const validation = validateInput(createTransferSchema, params);
  if (!validation.success) {
    return { error: validation.error };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "資金移動の作成権限がありません" };
  const auth = authResult.context;
  const access = authResult.access;

  // Only accounting/admin can create transfers
  if (!canCreateClubTransaction(access)) {
    return { error: "資金移動の作成には会計担当または管理者権限が必要です" };
  }

  const { data: transferId, error: rpcError } = await auth.supabase.rpc(
    "create_transfer",
    {
      p_date: params.date,
      p_amount: params.amount,
      p_from_account_id: params.fromAccountId,
      p_to_account_id: params.toAccountId,
      p_description: params.description,
      // Omitted optional RPC arguments fall back to the SQL default (NULL).
      p_receipt_url: params.receiptUrl ?? undefined,
      p_remarks: params.remarks ?? undefined,
      p_created_by: auth.profileId,
    },
  );

  if (rpcError) {
    console.error("[createTransfer] RPC error:", {
      code: rpcError.code,
      message: rpcError.message,
    });
    const mapped = mapTransferRpcError(rpcError, "create");
    if (mapped) return mapped;
    const receiptMessage = receiptAttachmentErrorMessage(rpcError);
    if (receiptMessage) return { error: receiptMessage };
    captureError(rpcError, "createTransfer RPC error");
    return { error: "資金移動の作成に失敗しました" };
  }

  revalidatePath("/ledger");
  return { success: true, transferId };
}

/**
 * Edit both legs of a transfer (資金移動) as one unit via update_transfer.
 * The expected versions of both legs guard against concurrent changes.
 * Accounting may edit current-fiscal-year transfers, admins any year; the RPC
 * enforces this again.
 */
export async function updateTransfer(params: {
  transferId: string;
  expectedFromVersion: number;
  expectedToVersion: number;
  date: string;
  amount: number;
  fromAccountId: string;
  toAccountId: string;
  description: string;
  remarks?: string | null;
}) {
  const validation = validateInput(updateTransferSchema, params);
  if (!validation.success) {
    return { error: validation.error };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "資金移動の編集権限がありません" };
  const auth = authResult.context;

  if (!isAdminOrAccounting(authResult.access)) {
    return { error: "資金移動の編集には会計担当または管理者権限が必要です" };
  }

  const { error: rpcError } = await auth.supabase.rpc("update_transfer", {
    p_transfer_id: params.transferId,
    p_expected_from_version: params.expectedFromVersion,
    p_expected_to_version: params.expectedToVersion,
    p_date: params.date,
    p_amount: params.amount,
    p_from_account_id: params.fromAccountId,
    p_to_account_id: params.toAccountId,
    p_description: params.description,
    // Omitted optional RPC arguments fall back to the SQL default (NULL).
    p_remarks: params.remarks ?? undefined,
  });

  if (rpcError) {
    console.error("[updateTransfer] RPC error:", {
      code: rpcError.code,
      message: rpcError.message,
    });
    const mapped = mapTransferRpcError(rpcError, "change");
    if (mapped) return mapped;
    captureError(rpcError, "updateTransfer RPC error");
    return { error: "資金移動の更新に失敗しました" };
  }

  revalidatePath("/ledger");
  return { success: true as const };
}

/**
 * Delete both legs of a transfer (資金移動) as one unit via delete_transfer.
 * The row audit trigger keeps a full snapshot of each deleted leg.
 */
export async function deleteTransfer(params: {
  transferId: string;
  expectedFromVersion: number;
  expectedToVersion: number;
}) {
  const validation = validateInput(deleteTransferSchema, params);
  if (!validation.success) {
    return { error: validation.error };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "資金移動の削除権限がありません" };
  const auth = authResult.context;

  if (!isAdminOrAccounting(authResult.access)) {
    return { error: "資金移動の削除には会計担当または管理者権限が必要です" };
  }

  const { error: rpcError } = await auth.supabase.rpc("delete_transfer", {
    p_transfer_id: params.transferId,
    p_expected_from_version: params.expectedFromVersion,
    p_expected_to_version: params.expectedToVersion,
  });

  if (rpcError) {
    console.error("[deleteTransfer] RPC error:", {
      code: rpcError.code,
      message: rpcError.message,
    });
    const mapped = mapTransferRpcError(rpcError, "change");
    if (mapped) return mapped;
    captureError(rpcError, "deleteTransfer RPC error");
    return { error: "資金移動の削除に失敗しました" };
  }

  revalidatePath("/ledger");
  return { success: true as const };
}
