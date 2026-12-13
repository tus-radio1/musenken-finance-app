"use server";

import { z } from "zod";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { isAdmin } from "@/lib/roles/permissions";
import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { readEligibleManagerPurchaseItems } from "@/lib/subsidy-purchase-data";
import { purchaseErrorMessage, type EligiblePurchaseItem } from "@/lib/subsidy-purchase";
import { reportError } from "@/lib/report-error";

export type CorrectionCandidates = { addEnabled: boolean; items: EligiblePurchaseItem[] } | { error: string };

/**
 * Items a correction may newly allocate to: approved, unfiled linked items of
 * the purchase's group. Adding a pair needs the flag, read server-side and
 * failing closed; without it the dialog only removes or re-allocates.
 */
export async function fetchCorrectionCandidates(transactionId: string): Promise<CorrectionCandidates> {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!isAdmin(authResult.access)) return { error: purchaseErrorMessage("subsidy_purchase_permission_denied") };
  if (!z.string().uuid().safeParse(transactionId).success) return { error: purchaseErrorMessage("subsidy_invalid_input") };
  if (!(await isSubsidyPurchaseEnabled())) return { addEnabled: false, items: [] };
  const auth = authResult.context;
  const { data: tx, error } = await auth.supabase.from("transactions")
    .select("accounting_group_id").eq("id", transactionId).is("deleted_at", null).maybeSingle();
  if (error || !tx?.accounting_group_id) {
    if (error) reportError(error, "fetchCorrectionCandidates Transaction lookup");
    return { error: purchaseErrorMessage("subsidy_purchase_not_found") };
  }
  try {
    const items = await readEligibleManagerPurchaseItems(auth);
    return { addEnabled: true, items: items.filter((item) => item.accounting_group_id === tx.accounting_group_id) };
  } catch (error) {
    reportError(error, "fetchCorrectionCandidates");
    return { error: "支援金品目の取得に失敗しました" };
  }
}
