"use server";

import { revalidatePath } from "next/cache";
import { cashCountInputSchema, type CashCountInput } from "@/lib/cash-count";
import { uuidSchema, validateInput } from "@/lib/validations";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { canManageCashCounts } from "@/lib/roles/permissions";
import { reportError } from "@/lib/report-error";
import type { TablesInsert } from "@/lib/database.types";

type CashCountActionResult = { success: true } | { error: string };

const FORBIDDEN_ERROR = "金庫の枚数を操作する権限がありません";
const INVALID_INPUT_ERROR = "入力データが不正です";
const NOT_FOUND_ERROR = "対象の記録が見つかりません";

/** Column values of a validated input (the database fills the created and updated columns). */
function toRow(input: CashCountInput): Omit<TablesInsert<"cash_counts">, "id"> {
  return {
    counted_on: input.countedOn,
    ...input.yen,
    foreign_items: input.foreignItems,
    note: input.note,
  };
}

/** Maps a database error to the message shown to the user; unexpected ones are reported. */
function writeFailure(error: { code?: string }, context: string, fallback: string): { error: string } {
  if (error.code === "42501") return { error: FORBIDDEN_ERROR };
  if (error.code === "23514") return { error: INVALID_INPUT_ERROR };
  reportError(error, context);
  return { error: fallback };
}

export async function createCashCount(input: unknown): Promise<CashCountActionResult> {
  const validation = validateInput(cashCountInputSchema, input);
  if (!validation.success) return { error: validation.error };

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canManageCashCounts(authResult.access)) return { error: FORBIDDEN_ERROR };

  const { error } = await authResult.context.supabase
    .from("cash_counts")
    .insert(toRow(validation.data));
  if (error) return writeFailure(error, "createCashCount insert error", "金庫の枚数の登録に失敗しました");

  revalidatePath("/cash-box");
  revalidatePath("/audit-logs");
  return { success: true };
}

export async function updateCashCount(id: string, input: unknown): Promise<CashCountActionResult> {
  const idValidation = validateInput(uuidSchema, id);
  if (!idValidation.success) return { error: INVALID_INPUT_ERROR };
  const validation = validateInput(cashCountInputSchema, input);
  if (!validation.success) return { error: validation.error };

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canManageCashCounts(authResult.access)) return { error: FORBIDDEN_ERROR };

  const { data, error } = await authResult.context.supabase
    .from("cash_counts")
    .update(toRow(validation.data))
    .eq("id", idValidation.data)
    .select("id");
  if (error) return writeFailure(error, "updateCashCount update error", "金庫の枚数の更新に失敗しました");
  if (!data || data.length === 0) return { error: NOT_FOUND_ERROR };

  revalidatePath("/cash-box");
  revalidatePath("/audit-logs");
  return { success: true };
}

export async function deleteCashCount(id: string): Promise<CashCountActionResult> {
  const idValidation = validateInput(uuidSchema, id);
  if (!idValidation.success) return { error: INVALID_INPUT_ERROR };

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!canManageCashCounts(authResult.access)) return { error: FORBIDDEN_ERROR };

  const { data, error } = await authResult.context.supabase
    .from("cash_counts")
    .delete()
    .eq("id", idValidation.data)
    .select("id");
  if (error) return writeFailure(error, "deleteCashCount delete error", "金庫の枚数の削除に失敗しました");
  if (!data || data.length === 0) return { error: NOT_FOUND_ERROR };

  revalidatePath("/cash-box");
  revalidatePath("/audit-logs");
  return { success: true };
}
