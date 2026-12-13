"use server";

import { revalidatePath, updateTag } from "next/cache";
import {
  upsertBudgetSchema,
  createFiscalYearBudgetsSchema,
  toggleAccountingGroupActiveSchema,
  deleteGroupYearDataSchema,
  createAccountingGroupSchema,
  validateInput,
} from "@/lib/validations";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import type { AuthContext } from "@/lib/auth/types";
import type { RoleAccessContext } from "@/lib/roles/types";
import {
  canCreateFiscalYear,
  canEditBudget,
  canManageGroups,
} from "@/lib/roles/permissions";
import { captureError, reportError } from "@/lib/report-error";

// Group management must not bypass D4 through service-role budget writes.
async function checkGroupBudgetYear(
  auth: AuthContext,
  access: RoleAccessContext,
  fiscalYear: number,
): Promise<string | null> {
  const { data: fy, error } = await auth.supabase
    .from("fiscal_years")
    .select("is_current")
    .eq("year", fiscalYear)
    .maybeSingle();
  if (error) {
    reportError(error, "checkGroupBudgetYear Fiscal year fetch error");
    return "会計年度の取得に失敗しました";
  }
  if (!fy) return "会計年度が未設定です";
  return canEditBudget(access, { isCurrent: fy.is_current === true })
    ? null
    : "予算の編集権限がありません";
}

export async function upsertBudget(
  accountingGroupId: string,
  amount: number,
  fiscalYear?: number,
  carryoverAmount?: number,
) {
  const validation = validateInput(upsertBudgetSchema, {
    accountingGroupId,
    amount,
    carryoverAmount: carryoverAmount ?? 0,
    fiscalYear,
  });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const auth = authResult.context;
  const access = authResult.access;

  // 会計年度はサーバー側で解決する（指定があればその年度、なければ現在の年度）。
  // クライアントが送る年度をそのまま信用せず、実在と is_current を確認する。
  const fyQuery = auth.supabase.from("fiscal_years").select("year, is_current");
  const { data: fy, error: fyError } = await (fiscalYear
    ? fyQuery.eq("year", fiscalYear)
    : fyQuery.eq("is_current", true)
  ).maybeSingle();

  if (fyError) {
    reportError(fyError, "upsertBudget Fiscal year fetch error");
    return { error: "会計年度の取得に失敗しました" };
  }
  if (!fy) {
    return { error: "会計年度が未設定です" };
  }

  // 予算の編集: 管理者は常に可、会計は現在の年度のみ、班長は不可（D4）
  if (!canEditBudget(access, { isCurrent: fy.is_current === true })) {
    return { error: "予算の編集権限がありません" };
  }
  const { data: budgetId, error: rpcError } = await auth.supabase.rpc(
    "upsert_budget",
    {
      p_group_id: accountingGroupId,
      p_amount: amount,
      p_fiscal_year: fy.year,
      p_carryover_amount: carryoverAmount ?? 0,
    },
  );
  if (rpcError || !budgetId) {
    console.error("[upsertBudget] RPC error:", rpcError);
    if (rpcError?.code === "P0002") return { error: "会計年度が未設定です" };
    if (rpcError?.code === "42501") return { error: "予算の編集権限がありません" };
    captureError(rpcError ?? new Error("Budget id missing"), "upsertBudget RPC error");
    return { error: "予算の保存に失敗しました" };
  }

  revalidatePath("/budget");
  return { success: true };
}

export async function createFiscalYearBudgets(
  year: number,
  budgets: { groupId: string; amount: number; carryoverAmount?: number }[],
) {
  const validation = validateInput(createFiscalYearBudgetsSchema, {
    year,
    budgets,
  });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const auth = authResult.context;
  const access = authResult.access;

  // 役割確認（グローバル管理者 or 会計ロールのみ）
  if (!canCreateFiscalYear(access)) {
    return { error: "新規年度を作成する権限がありません" };
  }

  const { data: createdYear, error: rpcError } = await auth.supabase.rpc(
    "create_fiscal_year_budgets",
    {
      p_year: year,
      p_budgets: budgets.map((budget) => ({
        groupId: budget.groupId,
        amount: budget.amount,
        carryoverAmount: budget.carryoverAmount ?? 0,
      })),
    },
  );
  if (rpcError || createdYear !== year) {
    console.error("[createFiscalYearBudgets] RPC error:", rpcError);
    if (rpcError?.code === "23505") return { error: `${year}年度は既に存在します` };
    if (rpcError?.code === "42501") return { error: "新規年度を作成する権限がありません" };
    captureError(rpcError ?? new Error("Created year mismatch"), "createFiscalYearBudgets RPC error");
    return { error: "年度または予算の作成に失敗しました" };
  }

  revalidatePath("/budget");
  return { success: true };
}

export async function toggleAccountingGroupActive(
  groupId: string,
  isActive: boolean,
) {
  const validation = validateInput(toggleAccountingGroupActiveSchema, {
    groupId,
    isActive,
  });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const access = authResult.access;

  // Admins and accounting can toggle group active status
  if (!canManageGroups(access)) {
    return { error: "グループの有効/無効を切り替える権限がありません" };
  }

  const { data: updatedGroupId, error: rpcError } = await authResult.context.supabase.rpc(
    "toggle_accounting_group_active",
    { p_group_id: groupId, p_is_active: isActive },
  );
  if (rpcError || updatedGroupId !== groupId) {
    console.error("[toggleAccountingGroupActive] RPC error:", rpcError);
    if (rpcError?.code === "P0002") return { error: "対象の会計グループが見つかりません" };
    captureError(rpcError ?? new Error("Updated group mismatch"), "toggleAccountingGroupActive RPC error");
    return { error: "グループの状態更新に失敗しました" };
  }

  updateTag("accounting_groups");
  revalidatePath("/budget");
  return { success: true };
}

export async function deleteGroupYearData(
  groupId: string,
  fiscalYear: number,
) {
  const validation = validateInput(deleteGroupYearDataSchema, {
    groupId,
    fiscalYear,
  });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const access = authResult.access;

  // Admins and accounting can delete group year data within D4
  if (!canManageGroups(access)) {
    return { error: "データを削除する権限がありません" };
  }

  const yearError = await checkGroupBudgetYear(authResult.context, access, fiscalYear);
  if (yearError) return { error: yearError };

  const { error: rpcError } = await authResult.context.supabase.rpc(
    "delete_group_year_data",
    { p_group_id: groupId, p_fiscal_year: fiscalYear },
  );
  if (rpcError) {
    console.error("[deleteGroupYearData] RPC error:", rpcError);
    if (rpcError.code === "P0002") return { error: "会計年度が未設定です" };
    if (rpcError.code === "42501") return { error: "データを削除する権限がありません" };
    if (rpcError.code === "23503") {
      return { error: "支援金と結びついた取引があるため削除できません" };
    }
    captureError(rpcError, "deleteGroupYearData RPC error");
    return { error: "予算データの削除に失敗しました" };
  }

  revalidatePath("/budget");
  return { success: true };
}

export async function createAccountingGroup(
  name: string,
  type: string,
  fiscalYear?: number,
  amount?: number,
  carryoverAmount?: number,
): Promise<{ success?: boolean; groupId?: string; error?: string }> {
  const validation = validateInput(createAccountingGroupSchema, { name, type });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const access = authResult.access;

  if (!canManageGroups(access)) {
    return { error: "会計グループを作成する権限がありません" };
  }

  if (fiscalYear !== undefined) {
    const yearError = await checkGroupBudgetYear(authResult.context, access, fiscalYear);
    if (yearError) return { error: yearError };
  }

  const { data: groupId, error: rpcError } = await authResult.context.supabase.rpc(
    "create_accounting_group",
    {
      p_name: name,
      p_type: type,
      ...(fiscalYear !== undefined ? { p_fiscal_year: fiscalYear } : {}),
      p_amount: amount ?? 0,
      p_carryover_amount: carryoverAmount ?? 0,
    },
  );
  if (rpcError || !groupId) {
    console.error("[createAccountingGroup] RPC error:", rpcError);
    if (rpcError?.code === "23505") {
      return { error: `「${name}」は既に存在します` };
    }
    if (rpcError?.code === "P0002") return { error: "会計年度が未設定です" };
    if (rpcError?.code === "42501") return { error: "会計グループを作成する権限がありません" };
    captureError(rpcError ?? new Error("Created group id missing"), "createAccountingGroup RPC error");
    return { error: "会計グループの作成に失敗しました" };
  }

  updateTag("accounting_groups");
  revalidatePath("/budget");
  return { success: true, groupId };
}
