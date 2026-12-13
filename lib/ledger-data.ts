import "server-only";

import type { AuthContext } from "@/lib/auth/types";
import type { Tables } from "@/lib/database.types";
import type { RoleAccessContext } from "@/lib/roles/types";
import { canViewClubLedger, canViewGroup, isClubGroup } from "@/lib/roles/permissions";
import { getAccountingUserId } from "@/lib/system-config";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import {
  type TransactionRow,
  type SubsidyItemData,
  type WalletBalance,
  synthesizeLedgerRows,
} from "@/lib/ledger";
import {
  LEGACY_LEDGER_SUBSIDY_STATUSES,
  summarizeTransactionSubsidyLinks,
  summarizeConfirmedPurchaseAllocations,
  type ConfirmedPurchaseAllocationRecord,
  type SubsidyItemLinkRecord,
} from "@/lib/ledger-subsidy";
import { reportError } from "@/lib/report-error";

/** PostgREST `max_rows` (supabase/config.toml); the size of one page of every paged read. */
const PAGE_SIZE = 1000;
const CONFIRMED_TOTAL_ITEM_BATCH_SIZE = 100;

/**
 * Links of the group's transactions (Issue #90), read page by page so that a
 * truncated response can never drop a grant link and count unreceived grant
 * income. Links are summarized per transaction and never joined into the row
 * set, so a split receipt stays one ledger row. RLS hides items the caller
 * cannot read (the embed is null).
 */
export async function readGroupSubsidyLinks(
  supabase: AuthContext["supabase"],
  groupId: string,
  fyYear?: number,
): Promise<{ data: SubsidyItemLinkRecord[]; error: unknown }> {
  let rows: SubsidyItemLinkRecord[] = [];
  for (let from = 0; ; from += PAGE_SIZE) {
    let query = supabase
      .from("subsidy_item_links")
      .select(
        "id, transaction_id, role, subsidy_item_id, allocated_amount, actual_quantity, actual_unit_price, purchase_note, subsidy_items(name, status, version, requested_amount), transactions!inner(accounting_group_id, fiscal_year_id)",
      )
      .eq("transactions.accounting_group_id", groupId);
    if (typeof fyYear !== "undefined") {
      query = query.eq("transactions.fiscal_year_id", fyYear);
    }
    const { data, error } = await query
      .order("id", { ascending: true })
      .range(from, from + PAGE_SIZE - 1);
    if (error) return { data: [], error };

    const page = (data ?? []) as SubsidyItemLinkRecord[];
    rows = [...rows, ...page];
    if (page.length < PAGE_SIZE) return { data: rows, error: null };
  }
}

type GroupTransactionRecord = Pick<
  Tables<"transactions">,
  | "id" | "version" | "approved_at" | "date" | "amount" | "description"
  | "accounting_group_id" | "approval_status" | "receipt_url" | "created_by"
  | "approved_by" | "rejected_reason" | "remarks" | "subsidy_item_id"
  | "financial_account_id" | "transaction_kind" | "transfer_id"
>;

type LegacySubsidyItemRecord = Pick<
  Tables<"subsidy_items">,
  | "id" | "name" | "requested_amount" | "approved_amount" | "actual_amount"
  | "created_at" | "applicant_id" | "receipt_date" | "status" | "ledger_mode"
>;

/**
 * Live transactions of the group (Issue #78), read page by page so that rows
 * beyond PostgREST `max_rows` are never silently dropped from the totals. The
 * order is `date desc` with `id` as a unique tiebreaker, so no row can be
 * skipped or repeated across pages. Any page error fails the whole read.
 */
export async function readGroupTransactions(
  supabase: AuthContext["supabase"],
  groupId: string,
  fyYear?: number,
): Promise<{ data: GroupTransactionRecord[]; error: unknown }> {
  let rows: GroupTransactionRecord[] = [];
  for (let from = 0; ; from += PAGE_SIZE) {
    let query = supabase
      .from("transactions")
      .select(
        "id, version, approved_at, date, amount, description, accounting_group_id, approval_status, receipt_url, created_by, approved_by, rejected_reason, remarks, subsidy_item_id, financial_account_id, transaction_kind, transfer_id",
      )
      .eq("accounting_group_id", groupId)
      .is("deleted_at", null);
    if (typeof fyYear !== "undefined") {
      query = query.eq("fiscal_year_id", fyYear);
    }
    const { data, error } = await query
      .order("date", { ascending: false })
      .order("id", { ascending: true })
      .range(from, from + PAGE_SIZE - 1);
    if (error) return { data: [], error };

    const page = data ?? [];
    rows = [...rows, ...page];
    if (page.length < PAGE_SIZE) return { data: rows, error: null };
  }
}

/**
 * Legacy virtual subsidy items of the group (Issue #78), paged the same way
 * as the transactions so none is dropped from the synthesized ledger rows.
 */
async function readGroupLegacySubsidyItems(
  supabase: AuthContext["supabase"],
  groupId: string,
  fyYear?: number,
): Promise<{ data: LegacySubsidyItemRecord[]; error: unknown }> {
  let rows: LegacySubsidyItemRecord[] = [];
  for (let from = 0; ; from += PAGE_SIZE) {
    let query = supabase
      .from("subsidy_items")
      .select(
        "id, name, requested_amount, approved_amount, actual_amount, created_at, applicant_id, receipt_date, status, ledger_mode",
      )
      .eq("accounting_group_id", groupId)
      .in("status", [...LEGACY_LEDGER_SUBSIDY_STATUSES])
      .eq("ledger_mode", "legacy_virtual")
      .is("deleted_at", null);
    if (typeof fyYear !== "undefined") {
      query = query.eq("fiscal_year_id", fyYear);
    }
    const { data, error } = await query
      .order("id", { ascending: true })
      .range(from, from + PAGE_SIZE - 1);
    if (error) return { data: [], error };

    const page = data ?? [];
    rows = [...rows, ...page];
    if (page.length < PAGE_SIZE) return { data: rows, error: null };
  }
}

/**
 * Read all live purchase allocations for these items through the caller's RLS
 * client. The approval RPC uses this same set of nondeleted linked purchases.
 */
async function readConfirmedPurchaseAllocationTotals(
  supabase: AuthContext["supabase"],
  itemIds: string[],
): Promise<{ data: Map<string, string> | null; error: unknown }> {
  if (itemIds.length === 0) return { data: new Map(), error: null };

  const rows: ConfirmedPurchaseAllocationRecord[] = [];
  for (let start = 0; start < itemIds.length; start += CONFIRMED_TOTAL_ITEM_BATCH_SIZE) {
    const batch = itemIds.slice(start, start + CONFIRMED_TOTAL_ITEM_BATCH_SIZE);
    for (let from = 0; ; from += PAGE_SIZE) {
      const { data, error } = await supabase
        .from("subsidy_item_links")
        .select("subsidy_item_id, allocated_amount, transactions!inner(approval_status, approved_by, approved_at, deleted_at)")
        .in("subsidy_item_id", batch)
        .eq("role", "purchase")
        .is("transactions.deleted_at", null)
        .order("id", { ascending: true })
        .range(from, from + PAGE_SIZE - 1);
      if (error) return { data: null, error };

      const page = (data ?? []) as unknown as {
        subsidy_item_id: string;
        allocated_amount: number;
        transactions: {
          approval_status: string | null;
          approved_by: string | null;
          approved_at: string | null;
        } | null;
      }[];
      for (const row of page) {
        if (!row.transactions) {
          return { data: null, error: new Error("A linked purchase transaction was not readable") };
        }
        rows.push({
          subsidy_item_id: row.subsidy_item_id,
          allocated_amount: row.allocated_amount,
          approval_status: row.transactions.approval_status,
          approved_by: row.transactions.approved_by,
          approved_at: row.transactions.approved_at,
        });
      }
      if (page.length < PAGE_SIZE) break;
    }
  }

  return {
    data: summarizeConfirmedPurchaseAllocations(rows, itemIds),
    error: null,
  };
}

/**
 * Club-wide wallet balances (Issue #67) through the caller's RLS client.
 * The RPC sums every group's approved-onward, non-deleted transactions per
 * wallet through the end of `fyYear` (no cut-off when it is undefined), and
 * rejects callers who cannot view the club ledger. Returns `null` on any
 * error so the caller never shows a partial or zero balance as real.
 */
export async function readWalletBalances(
  supabase: AuthContext["supabase"],
  fyYear?: number,
): Promise<WalletBalance[] | null> {
  const { data, error } = await supabase.rpc(
    "get_wallet_balances",
    typeof fyYear === "undefined" ? {} : { p_fiscal_year_id: fyYear },
  );
  if (error) {
    reportError(error, "readWalletBalances Wallet balance fetch error");
    return null;
  }
  return (data ?? []).map((row) => ({
    id: row.id,
    name: row.name,
    is_active: row.is_active,
    balance: Number(row.balance) || 0,
  }));
}

type LedgerLookups = {
  profiles: { id: string; name: string }[];
  financialAccounts: { id: string; name: string }[];
};

/** Internal read shared by SSR and the authenticated Server Action.
 * Lookups may only come from server code, never from action arguments.
 * Group type is always read fresh with the user's RLS client for authorization.
 */
export async function readLedgerTransactions(
  auth: AuthContext,
  access: RoleAccessContext,
  params: { accountingGroupId: string; fyYear?: number },
  lookups?: LedgerLookups,
) {
  const requestedGroupId = params.accountingGroupId;

  // Check group type for access control. A missing group or a lookup error
  // denies access.
  const { data: groupInfo, error: groupError } = await auth.supabase
    .from("accounting_groups")
    .select("id, type")
    .eq("id", requestedGroupId)
    .maybeSingle();

  if (groupError) {
    reportError(groupError, "fetchLedgerTransactions Group fetch error");
  }
  if (!canViewGroup(access, groupError ? null : groupInfo)) {
    return { error: "アクセス権限がありません" as const };
  }

  // transactions, subsidy_items, profiles, budgets を並列取得 (RLS handles authorization)
  const txQuery = readGroupTransactions(auth.supabase, requestedGroupId, params.fyYear);
  const subsidyQuery = readGroupLegacySubsidyItems(auth.supabase, requestedGroupId, params.fyYear);

  const linksQuery = readGroupSubsidyLinks(auth.supabase, requestedGroupId, params.fyYear);

  // プロフィール取得は取引データ取得後に必要な ID だけを取得する（B-6/P-2 修正）
  const budgetQuery =
    typeof params.fyYear !== "undefined"
      ? auth.supabase
          .from("budgets")
          .select("amount, carryover_amount")
          .eq("accounting_group_id", requestedGroupId)
          .eq("fiscal_year_id", params.fyYear)
          .maybeSingle()
      : Promise.resolve({ data: null, error: null });

  // Wallet balances only matter for the club-wide summary (Issue #67).
  const walletBalancesQuery =
    groupInfo && isClubGroup(groupInfo) && canViewClubLedger(access)
      ? readWalletBalances(auth.supabase, params.fyYear)
      : Promise.resolve(undefined);

  const [txResult, subsidyResult, linksResult, budgetResult, { data: financialAccounts }, walletBalances] =
    await Promise.all([
      txQuery, subsidyQuery, linksQuery, budgetQuery,
      lookups
        ? Promise.resolve({ data: lookups.financialAccounts })
        : auth.supabase.from("financial_accounts").select("id, name").order("display_order"),
      walletBalancesQuery,
    ]);

  if (txResult.error) {
    reportError(txResult.error, "fetchLedgerTransactions Transaction fetch error");
    return { error: "データの取得に失敗しました" as const };
  }
  // Missing subsidy rows or links would silently change the totals: fail closed.
  if (subsidyResult.error) {
    reportError(subsidyResult.error, "fetchLedgerTransactions Subsidy fetch error");
    return { error: "データの取得に失敗しました" as const };
  }
  if (linksResult.error) {
    reportError(linksResult.error, "fetchLedgerTransactions Subsidy link fetch error");
    return { error: "データの取得に失敗しました" as const };
  }
  const subsidyLinks = summarizeTransactionSubsidyLinks(linksResult.data);

  const linkedItemIds = [...new Set(linksResult.data.map((link) => link.subsidy_item_id))];
  const confirmedTotalsResult = await readConfirmedPurchaseAllocationTotals(auth.supabase, linkedItemIds);
  if (confirmedTotalsResult.error) {
    reportError(confirmedTotalsResult.error, "fetchLedgerTransactions Confirmed subsidy allocation total fetch error");
  } else {
    const txRowsById = new Map((txResult.data ?? []).map((row) => [row.id, row]));
    for (const [transactionId, link] of subsidyLinks) {
      const transaction = txRowsById.get(transactionId);
      for (const item of link.items) {
        const confirmedTotal = confirmedTotalsResult.data?.get(item.id);
        if (confirmedTotal === undefined) continue;
        // The RPC marks this pending transaction approved before summing. Add
        // its allocation so the amount displayed equals that post-approval sum.
        const pendingAllocation = transaction?.approval_status === "pending"
          ? BigInt(item.allocated_amount ?? 0)
          : BigInt(0);
        item.confirmed_allocation_total = (BigInt(confirmedTotal) + pendingAllocation).toString();
      }
    }
  }

  const faNameMap: Record<string, string> = {};
  for (const fa of financialAccounts || []) {
    faNameMap[fa.id] = fa.name;
  }

  const txRows: TransactionRow[] = (txResult.data || []).map((row) => ({
    id: row.id,
    version: row.version,
    approved_at: row.approved_at,
    date: row.date,
    amount: row.amount,
    description: row.description,
    accounting_group_id: row.accounting_group_id,
    approval_status: row.approval_status,
    receipt_url: row.receipt_url,
    created_by: row.created_by,
    approved_by: row.approved_by,
    rejected_reason: row.rejected_reason,
    remarks: row.remarks,
    subsidy_item_id: row.subsidy_item_id,
    financial_account_id: row.financial_account_id,
    financial_account_name: faNameMap[row.financial_account_id] ?? null,
    transaction_kind: row.transaction_kind,
    transfer_id: row.transfer_id,
    ...(subsidyLinks.has(row.id) ? { subsidy_link: subsidyLinks.get(row.id) } : {}),
  }));
  const subsidyData = subsidyResult.data ?? [];

  // TransactionRow と 仮想行 を結合
  const combinedRows = synthesizeLedgerRows(
    txRows,
    subsidyData as SubsidyItemData[],
    requestedGroupId,
  );

  // プロフィール名マップ構築 — 取引に登場する ID のみを取得する（B-6/P-2）
  const profileIds = new Set<string>();
  for (const row of combinedRows) {
    if (row.created_by) profileIds.add(row.created_by);
    if (row.approved_by) profileIds.add(row.approved_by);
  }
  // 会計ユーザーIDは静的に名前を設定するので取得対象から除外可
  const accountingId = await getAccountingUserId();
  profileIds.delete(accountingId);

  let profileNameMap: Record<string, string> = {};
  const idArray = Array.from(profileIds);
  if (idArray.length > 0) {
    const profilesData = lookups
      ? lookups.profiles
      : (await auth.supabase.from("profiles").select("id, name")
          .in("id", idArray)).data;
    profileNameMap = Object.fromEntries(
      (profilesData || []).map((p) => [p.id, p.name || p.id]),
    );
  }
  profileNameMap[accountingId] = "会計";

  // Budget amount and carryover
  const budgetAmount = Number(budgetResult.data?.amount) || 0;
  const carryoverAmount = Number(budgetResult.data?.carryover_amount) || 0;

  const enriched = combinedRows.map((t) => ({
    ...t,
    accounting_group_type: groupInfo?.type ?? null,
    created_by_name: t.created_by
      ? profileNameMap[t.created_by] || "未登録"
      : "未登録",
    approved_by_name: t.approved_by
      ? profileNameMap[t.approved_by] || "未登録"
      : null,
    receipt_public_url: getReceiptViewUrl(t.receipt_url),
    remarks: t.remarks || null,
  }));

  return {
    data: enriched,
    budgetAmount,
    carryoverAmount,
    // undefined for non-club groups; null when the club read failed.
    walletBalances,
  };
}
