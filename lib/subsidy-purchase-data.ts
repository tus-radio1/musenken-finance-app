import "server-only";
import type { AuthContext } from "@/lib/auth/types";
import type { EligiblePurchaseItem } from "@/lib/subsidy-purchase";
import type { ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";
import { SUBSIDY_ACTIVE_STATUSES, SUBSIDY_PURCHASE_LINKABLE_STATUSES } from "@/lib/status-display";
import { summarizeTransactionSubsidyLinks } from "@/lib/ledger-subsidy";

type EligibleRow = Omit<EligiblePurchaseItem, "accounting_group_id"> & { accounting_group_id: string | null };

function toEligibleItems(rows: readonly EligibleRow[] | null): EligiblePurchaseItem[] {
  return (rows ?? []).flatMap((i) => i.accounting_group_id === null ? [] : [{
    id: i.id, name: i.name, status: i.status, version: i.version,
    accounting_group_id: i.accounting_group_id, requested_amount: i.requested_amount, approved_amount: i.approved_amount,
  }]);
}

async function readEligibleItems(auth: AuthContext, managerContext: boolean): Promise<EligiblePurchaseItem[]> {
  // Applicants get only their own current-year items (the RPC rejects past-year items for
  // non-admins); 会計/admin keep the full RLS-readable list.
  const { data, error } = managerContext
    ? await auth.supabase.from("subsidy_items")
      .select("id, name, status, version, accounting_group_id, requested_amount, approved_amount")
      .eq("ledger_mode", "linked").in("status", [...SUBSIDY_PURCHASE_LINKABLE_STATUSES]).eq("filing_locked", false).is("deleted_at", null)
    : await auth.supabase.from("subsidy_items")
      .select("id, name, status, version, accounting_group_id, requested_amount, approved_amount, fiscal_years!inner(is_current)")
      .eq("ledger_mode", "linked").in("status", [...SUBSIDY_PURCHASE_LINKABLE_STATUSES]).eq("filing_locked", false).is("deleted_at", null)
      .eq("applicant_id", auth.profileId).eq("fiscal_years.is_current", true);
  if (error) throw new Error("支援金品目の取得に失敗しました");
  return toEligibleItems(data);
}

/** Applicant entry point: only the actor's own linked items that can take a purchase (before or after 審査). */
export async function readEligiblePurchaseItems(auth: AuthContext): Promise<EligiblePurchaseItem[]> {
  return readEligibleItems(auth, false);
}

/** Manager entry point: RLS-readable linked items across applicants that can take a purchase. */
export async function readEligibleManagerPurchaseItems(auth: AuthContext): Promise<EligiblePurchaseItem[]> {
  return readEligibleItems(auth, true);
}

/**
 * Checklist source for the 経費申請 form: the actor's own, non-deleted,
 * current-year items that are still in progress, linkable or not.
 */
export async function readApplicantExpenseSubsidyItems(auth: AuthContext): Promise<ExpenseSubsidyItem[]> {
  const { data, error } = await auth.supabase.from("subsidy_items")
    .select("id, name, status, version, accounting_group_id, requested_amount, approved_amount, ledger_mode, filing_locked, fiscal_years!inner(is_current)")
    .eq("applicant_id", auth.profileId).is("deleted_at", null)
    .in("status", [...SUBSIDY_ACTIVE_STATUSES]).eq("fiscal_years.is_current", true)
    .order("created_at").order("id");
  if (error) throw new Error("支援金品目の取得に失敗しました");
  return (data ?? []).flatMap((i) => i.accounting_group_id === null ? [] : [{
    id: i.id, name: i.name, status: i.status, version: i.version,
    accounting_group_id: i.accounting_group_id, requested_amount: i.requested_amount, approved_amount: i.approved_amount,
    ledger_mode: i.ledger_mode, filing_locked: i.filing_locked,
  }]);
}

/** Page all links for these readable transactions; hidden item embeds remain null. */
export async function readPurchaseLinks(auth: AuthContext, transactionIds: string[]) {
  if (!transactionIds.length) return summarizeTransactionSubsidyLinks([]);
  const rows = [];
  for (let from = 0; ; from += 1000) {
    const { data, error } = await auth.supabase.from("subsidy_item_links")
      .select("id, transaction_id, role, subsidy_item_id, allocated_amount, actual_quantity, actual_unit_price, purchase_note, subsidy_items(name, status, version, requested_amount)")
      .in("transaction_id", transactionIds).order("id").range(from, from + 999);
    if (error) throw new Error("購入内訳の取得に失敗しました。再読み込みしてください");
    rows.push(...data ?? []);
    if ((data?.length ?? 0) < 1000) return summarizeTransactionSubsidyLinks(rows);
  }
}
