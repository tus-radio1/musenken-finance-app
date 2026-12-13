"use server";

import { z } from "zod";
import { readPurchaseLinks } from "@/lib/subsidy-purchase-data";
import { isConfirmedPurchase } from "@/lib/subsidy-purchase";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { canManageSubsidies } from "@/lib/roles/permissions";
import { conversionInput, executionInput, conversionResult, conversionErrorMessage } from "@/lib/subsidy-conversion";
import { reportError } from "@/lib/report-error";

async function convert(raw: unknown, dryRun: boolean) {
  const input = (dryRun ? conversionInput : executionInput).safeParse(raw);
  if (!input.success) return { error: "理由と紐付け金額を確認してください" };
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const { context: auth, access } = authResult;
  if (access.isTier7 || !canManageSubsidies(access)) return { error: "移行を実行する権限がありません" };
  const p = input.data;
  const delta = "delta" in p ? p.delta as z.infer<typeof executionInput.shape.delta> : null;
  const expectedDelta = delta ? {
    fiscal_year_id: delta.fiscal_year_id,
    accounting_group_id: delta.accounting_group_id,
    expenses: delta.expenses,
    pending: delta.pending,
    income: delta.income,
  } : null;
  const { data, error } = await auth.supabase.rpc("convert_subsidy_to_linked", {
    p_id: p.id, p_expected_status: p.status, p_expected_version: p.version,
    p_verified_transactions: p.transactions, p_reason: p.reason, p_dry_run: dryRun,
    p_expected_report_delta: expectedDelta,
  });
  if (error) return { error: conversionErrorMessage(error.message, error.code) ?? "移行の結果を確認できませんでした。再読み込みしてください" };
  const result = conversionResult.safeParse(data);
  if (!result.success || result.data.dry_run !== dryRun || result.data.applied === dryRun) {
    return { error: "移行の結果を確認できませんでした。再読み込みしてください" };
  }
  if (result.data.applied) {
    for (const path of ["/subsidies", "/subsidies/manage", "/subsidies/manage/conversion", "/applications", "/ledger", "/budget", "/"]) revalidatePath(path);
  }
  return { data: result.data };
}

export async function previewSubsidyConversion(input: unknown) {
  return convert(input, true);
}

export async function executeSubsidyConversion(input: unknown) {
  return convert(input, false);
}

export async function searchConversionPurchases(groupId: string, search: string) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const { context: auth, access } = authResult;
  if (access.isTier7 || !canManageSubsidies(access)) return { error: "権限がありません" };
  if (!z.string().uuid().safeParse(groupId).success || !z.string().trim().min(1).max(200).safeParse(search).success) {
    return { error: "検索語を入力してください" };
  }
  const { data, error } = await auth.supabase.from("transactions")
    .select("id, version, date, amount, approval_status, description, approved_by, approved_at, receipt_url")
    .eq("accounting_group_id", groupId).eq("transaction_kind", "expense").lt("amount", 0)
    .is("deleted_at", null).is("transfer_id", null).is("subsidy_item_id", null)
    .not("receipt_url", "is", null)
    .ilike("description", `%${search.trim().replace(/[\\%_]/g, "\\$&")}%`)
    .order("date", { ascending: false }).limit(50);
  if (error) {
    reportError(error, "searchConversionPurchases Search failed");
    return { error: "経費申請を検索できませんでした" };
  }
  try {
    const links = await readPurchaseLinks(auth, data.map((tx) => tx.id));
    return { data: data.flatMap((tx) => {
      const link = links.get(tx.id);
      if (!tx.receipt_url?.trim() || link?.role === "grant" ||
          (tx.approval_status !== "pending" && !isConfirmedPurchase(tx)) ||
          (tx.approval_status === "refunded" && link)) return [];
      const capacity = Math.abs(tx.amount) - (link?.items.reduce((sum, item) => sum + (item.allocated_amount ?? 0), 0) ?? 0);
      return capacity > 0 ? [{
        transaction_id: tx.id, version: tx.version, date: tx.date, amount: Math.abs(tx.amount),
        approval_status: tx.approval_status, description: tx.description, unallocated_amount: capacity,
      }] : [];
    }) };
  } catch (error) {
    reportError(error, "searchConversionPurchases");
    return { error: "経費申請の紐付け情報を取得できませんでした" };
  }
}
