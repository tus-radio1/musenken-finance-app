"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import {
  FINANCIAL_ACCOUNT_DB_MESSAGES,
  createFinancialAccountSchema,
  renameFinancialAccountSchema,
} from "@/lib/financial-accounts";
import { uuidSchema, validateInput } from "@/lib/validations";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { canManageFinancialAccounts } from "@/lib/roles/permissions";
import { reportError } from "@/lib/report-error";

type FinancialAccountActionResult = { success: true } | { error: string };

const FORBIDDEN_ERROR = "財布を管理する権限がありません";
const INVALID_INPUT_ERROR = "入力データが不正です";
const NOT_FOUND_ERROR = "対象の財布が見つかりません";
const DUPLICATE_NAME_ERROR = "同じ名前の財布がすでにあります（停止中のものを含みます）";
const LAST_ACTIVE_CASH_ERROR =
  "有効な金庫が 1 つもなくなるため、停止できません。先に別の金庫を追加してください";
const NONZERO_BALANCE_ERROR =
  "残高が 0 円ではないため、停止できません。先に資金移動で別の財布へ移してください";
const NOT_ALLOWED_ERROR = "この操作はできません";

const isActiveSchema = z.boolean();

/** Pages that read the wallet list or show its changes. */
function revalidateWalletPages(): void {
  revalidatePath("/admin/financial-accounts");
  revalidatePath("/ledger");
  revalidatePath("/applications");
  revalidatePath("/");
  revalidatePath("/subsidies/manage");
  revalidatePath("/audit-logs");
}

/** Maps a database error to the message shown to the user; unexpected ones are reported. */
function writeFailure(
  error: { code?: string; message?: string },
  context: string,
  fallback: string,
): { error: string } {
  if (error.code === "42501") return { error: FORBIDDEN_ERROR };
  if (error.code === "23505") return { error: DUPLICATE_NAME_ERROR };
  if (error.code === "23514") {
    switch (error.message) {
      case FINANCIAL_ACCOUNT_DB_MESSAGES.lastActiveCash:
        return { error: LAST_ACTIVE_CASH_ERROR };
      case FINANCIAL_ACCOUNT_DB_MESSAGES.nonzeroBalance:
        return { error: NONZERO_BALANCE_ERROR };
      case FINANCIAL_ACCOUNT_DB_MESSAGES.immutableColumn:
      case FINANCIAL_ACCOUNT_DB_MESSAGES.deleteNotAllowed:
        return { error: NOT_ALLOWED_ERROR };
      default:
        return { error: INVALID_INPUT_ERROR };
    }
  }
  reportError(error, context);
  return { error: fallback };
}

export async function createFinancialAccount(input: unknown): Promise<FinancialAccountActionResult> {
  const validation = validateInput(createFinancialAccountSchema, input);
  if (!validation.success) return { error: validation.error };

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canManageFinancialAccounts(authResult.access)) return { error: FORBIDDEN_ERROR };

  // The database appends the wallet at the end of the display order and starts it active.
  const { error } = await authResult.context.supabase
    .from("financial_accounts")
    .insert({ name: validation.data.name, type: validation.data.type });
  if (error) return writeFailure(error, "createFinancialAccount insert error", "財布の追加に失敗しました");

  revalidateWalletPages();
  return { success: true };
}

export async function renameFinancialAccount(id: string, input: unknown): Promise<FinancialAccountActionResult> {
  const idValidation = validateInput(uuidSchema, id);
  if (!idValidation.success) return { error: INVALID_INPUT_ERROR };
  const validation = validateInput(renameFinancialAccountSchema, input);
  if (!validation.success) return { error: validation.error };

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canManageFinancialAccounts(authResult.access)) return { error: FORBIDDEN_ERROR };

  const { data, error } = await authResult.context.supabase
    .from("financial_accounts")
    .update({ name: validation.data.name })
    .eq("id", idValidation.data)
    .select("id");
  if (error) return writeFailure(error, "renameFinancialAccount update error", "財布の名前の変更に失敗しました");
  if (!data || data.length === 0) return { error: NOT_FOUND_ERROR };

  revalidateWalletPages();
  return { success: true };
}

export async function setFinancialAccountActive(
  id: string,
  isActive: unknown,
): Promise<FinancialAccountActionResult> {
  const idValidation = validateInput(uuidSchema, id);
  if (!idValidation.success) return { error: INVALID_INPUT_ERROR };
  const activeValidation = validateInput(isActiveSchema, isActive);
  if (!activeValidation.success) return { error: INVALID_INPUT_ERROR };

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canManageFinancialAccounts(authResult.access)) return { error: FORBIDDEN_ERROR };

  const { data, error } = await authResult.context.supabase
    .from("financial_accounts")
    .update({ is_active: activeValidation.data })
    .eq("id", idValidation.data)
    .select("id");
  if (error) {
    return writeFailure(
      error,
      "setFinancialAccountActive update error",
      activeValidation.data ? "財布の再開に失敗しました" : "財布の停止に失敗しました",
    );
  }
  if (!data || data.length === 0) return { error: NOT_FOUND_ERROR };

  revalidateWalletPages();
  return { success: true };
}
