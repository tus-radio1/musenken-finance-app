import "server-only";

import type { SupabaseServerClient } from "@/lib/auth/types";
import { isAdmin } from "@/lib/roles/permissions";
import type { RoleAccessContext } from "@/lib/roles/types";
import { getAccountingUserId } from "@/lib/system-config";
import {
  QUEUE_LIMIT,
  getQueueRowMode,
  type QueueRow,
} from "@/lib/approval-queue";
import { reportError } from "@/lib/report-error";

const ACCOUNTING_DISPLAY_NAME = "会計";
const UNKNOWN_APPLICANT_NAME = "不明";

type QueueGroup = { id: string; name: string; type: string | null };

export type ApprovalQueueResult = {
  rows: QueueRow[];
  /** Pending rows visible to the viewer, including those beyond QUEUE_LIMIT. */
  totalCount: number;
  /** The queue itself could not be loaded. */
  loadError: boolean;
  /**
   * Subsidy links could not be read, so linked rows cannot be told apart.
   * Every row is then shown without inline actions (fail closed).
   */
  linkError: boolean;
};

export const EMPTY_APPROVAL_QUEUE: ApprovalQueueResult = {
  rows: [],
  totalCount: 0,
  loadError: false,
  linkError: false,
};

type Context = {
  supabase: SupabaseServerClient;
  profileId: string;
  access: RoleAccessContext;
  currentFiscalYear: number | undefined;
  groups: readonly QueueGroup[];
};

/**
 * Pending expense requests across every group, oldest submission first.
 *
 * RLS already lets 管理者 and 会計 read every group, so this is a plain query.
 * 会計 sees the current fiscal year only (it cannot decide past years); 管理者
 * sees all years. The viewer's own requests are excluded: nobody can decide
 * their own request.
 */
export async function readApprovalQueue(ctx: Context): Promise<ApprovalQueueResult> {
  const { supabase, profileId, access, currentFiscalYear, groups } = ctx;
  const admin = isAdmin(access);
  // 会計 without a known current year has nothing it may decide.
  if (!admin && typeof currentFiscalYear === "undefined") return EMPTY_APPROVAL_QUEUE;

  let query = supabase
    .from("transactions")
    .select(
      "id, date, created_at, amount, description, accounting_group_id, fiscal_year_id, created_by, financial_account_id",
      { count: "exact" },
    )
    .eq("approval_status", "pending")
    .is("deleted_at", null)
    .neq("transaction_kind", "transfer")
    // created_by is nullable and `neq` would drop NULL rows too; the server
    // can still decide those, so keep them. The count shares this filter.
    .or(`created_by.is.null,created_by.neq.${profileId}`);
  if (!admin && typeof currentFiscalYear !== "undefined") {
    query = query.eq("fiscal_year_id", currentFiscalYear);
  }
  const { data, error, count } = await query
    .order("created_at", { ascending: true })
    .limit(QUEUE_LIMIT);
  if (error) {
    reportError(error, "ApprovalQueueError");
    return { ...EMPTY_APPROVAL_QUEUE, loadError: true };
  }
  const txRows = data ?? [];
  if (txRows.length === 0) return { ...EMPTY_APPROVAL_QUEUE, totalCount: count ?? 0 };

  const ids = txRows.map((row) => row.id);
  const accountingId = await getAccountingUserId();
  const creatorIds = [
    ...new Set(
      txRows
        .map((row) => row.created_by)
        .filter((id): id is string => !!id && id !== accountingId),
    ),
  ];

  const [linkResult, profileResult] = await Promise.all([
    supabase
      .from("subsidy_item_links")
      .select("transaction_id, role")
      .in("transaction_id", ids)
      .in("role", ["purchase", "grant"]),
    creatorIds.length > 0
      ? supabase.from("profiles").select("id, name").in("id", creatorIds)
      : Promise.resolve({ data: [], error: null }),
  ]);

  const linkError = !!linkResult.error;
  if (linkError) reportError(linkResult.error, "ApprovalQueueLinkError");
  if (profileResult.error) reportError(profileResult.error, "ApprovalQueueProfileError");

  const linkedIds = new Set((linkResult.data ?? []).map((link) => link.transaction_id));
  const names = new Map<string, string>(
    (profileResult.data ?? []).map((p) => [p.id, p.name || UNKNOWN_APPLICANT_NAME]),
  );
  names.set(accountingId, ACCOUNTING_DISPLAY_NAME);
  const groupById = new Map(groups.map((group) => [group.id, group]));

  const rows = txRows.map((tx): QueueRow => {
    const group = groupById.get(tx.accounting_group_id);
    return {
      id: tx.id,
      date: tx.date,
      createdAt: tx.created_at ?? tx.date,
      amount: Number(tx.amount),
      description: tx.description ?? "",
      groupId: tx.accounting_group_id,
      groupName: group?.name ?? UNKNOWN_APPLICANT_NAME,
      fiscalYear: tx.fiscal_year_id,
      creatorId: tx.created_by,
      creatorName: (tx.created_by && names.get(tx.created_by)) || UNKNOWN_APPLICANT_NAME,
      financialAccountId: tx.financial_account_id,
      // Without the link read, no row may offer an inline decision.
      mode: linkError
        ? "none"
        : getQueueRowMode(
            access,
            {
              createdBy: tx.created_by,
              groupType: group?.type ?? null,
              isSubsidyLinked: linkedIds.has(tx.id),
              fiscalYear: tx.fiscal_year_id,
            },
            { actorId: profileId, currentFiscalYear },
          ),
    };
  });

  return { rows, totalCount: count ?? rows.length, loadError: false, linkError };
}

/**
 * Number of subsidy applications waiting for 会計 to receive them (状態: 受付中).
 * Same fiscal-year scope as the transaction queue. `null` on a read error.
 */
export async function readPendingSubsidyCount(
  supabase: SupabaseServerClient,
  access: RoleAccessContext,
  currentFiscalYear: number | undefined,
): Promise<number | null> {
  const admin = isAdmin(access);
  if (!admin && typeof currentFiscalYear === "undefined") return 0;

  let query = supabase
    .from("subsidy_items")
    .select("id", { count: "exact", head: true })
    .eq("status", "pending")
    .is("deleted_at", null);
  if (!admin && typeof currentFiscalYear !== "undefined") {
    query = query.eq("fiscal_year_id", currentFiscalYear);
  }
  const { count, error } = await query;
  if (error) {
    reportError(error, "PendingSubsidyCountError");
    return null;
  }
  return count ?? 0;
}
