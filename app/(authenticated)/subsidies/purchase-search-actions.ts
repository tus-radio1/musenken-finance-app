"use server";

import { z } from "zod";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { canLinkExistingPurchase } from "@/lib/roles/permissions";
import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { readPurchaseLinks } from "@/lib/subsidy-purchase-data";
import { isConfirmedPurchase } from "@/lib/subsidy-purchase";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import { reportError } from "@/lib/report-error";

export async function searchExistingSubsidyPurchases(groupId: string, search: string) {
  const auth = await resolveAuthWithRoles();
  if (!auth.ok) return { error: auth.error };
  if (!canLinkExistingPurchase(auth.access) || !await isSubsidyPurchaseEnabled()) return { error: "この購入を操作する権限がありません" };
  if (!z.string().uuid().safeParse(groupId).success || typeof search !== "string" || search.length > 200) return { error: "入力データが不正です" };
  try {
    const { data, error } = await auth.context.supabase.from("transactions")
      .select("id, version, date, amount, description, approval_status, approved_by, approved_at, receipt_url, created_by, fiscal_year_id, profiles!transactions_created_by_fkey(name), fiscal_years(is_current)")
      .eq("accounting_group_id", groupId).eq("transaction_kind", "expense").lt("amount", 0)
      .is("deleted_at", null).is("subsidy_item_id", null).not("receipt_url", "is", null)
      .ilike("description", `%${search.replace(/[\\%_]/g, "\\$&")}%`).order("date", { ascending: false }).limit(50);
    if (error) { reportError(error, "purchase search"); return { error: "経費申請の取得に失敗しました" }; }
    const links = await readPurchaseLinks(auth.context, (data ?? []).map((t) => t.id));
    return { data: (data ?? []).filter((t) => (t.approval_status === "pending" || isConfirmedPurchase(t)) && links.get(t.id)?.role !== "grant").map((t) => ({ ...t, subsidy_link: links.get(t.id), receipt_view_url: getReceiptViewUrl(t.receipt_url) })) };
  } catch (error) { reportError(error, "purchase search"); return { error: "経費申請の取得に失敗しました" }; }
}

/** Shared form options for dashboard and ledger entry points as well as applications. */
/** `includeChecklist` is false for forms that never show the 経費申請 checklist (edits, 「購入を記録」). */
export async function fetchSubsidyPurchaseFormOptions(managerContext = false, includeChecklist = true) {
  const auth = await resolveAuthWithRoles();
  if (!auth.ok) return { error: auth.error };
  if (auth.access.isTier7) return { enabled: false, items: [], expenseItems: [] };
  if (managerContext && !canLinkExistingPurchase(auth.access)) return { error: "この購入を操作する権限がありません" };
  const enabled = await isSubsidyPurchaseEnabled();
  if (!enabled) return { enabled, items: [], expenseItems: [] };
  const { readApplicantExpenseSubsidyItems, readEligibleManagerPurchaseItems, readEligiblePurchaseItems } = await import("@/lib/subsidy-purchase-data");
  try {
    if (managerContext) return { enabled, items: await readEligibleManagerPurchaseItems(auth.context), expenseItems: [] };
    const [items, expenseItems] = await Promise.all([readEligiblePurchaseItems(auth.context), includeChecklist ? readApplicantExpenseSubsidyItems(auth.context) : []]);
    return { enabled, items, expenseItems };
  }
  catch (error) { reportError(error, "purchase form"); return { error: "支援金品目の取得に失敗しました" }; }
}
