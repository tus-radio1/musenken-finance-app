import "server-only";
import { z } from "zod";
import { Constants } from "@/lib/database.types";
import type { AuthContext } from "@/lib/auth/types";
import type {
  GrantAllocationView,
  GrantCandidate,
  GrantEntryState,
  GrantHistoryEntry,
  GrantWallet,
  ItemGrantSummary,
} from "@/lib/subsidy-grant";

/**
 * Grant (支援課入金) reads for /subsidies/manage (PR7 spec 8.1, 8.4). Every
 * read uses the caller's RLS and pages explicitly. A failed or malformed read
 * throws, so the caller shows an error state; it never becomes a zero total.
 * A grant transaction hidden by RLS makes that item's totals unavailable.
 */

const PAGE_SIZE = 1000;
const IN_CHUNK = 100;

function chunks<T>(values: readonly T[]): T[][] {
  const result: T[][] = [];
  for (let index = 0; index < values.length; index += IN_CHUNK) result.push(values.slice(index, index + IN_CHUNK));
  return result;
}

const linkRowSchema = z.object({
  transaction_id: z.string().uuid(),
  subsidy_item_id: z.string().uuid(),
  role: z.enum(["purchase", "grant"]),
  allocated_amount: z.number().int().positive(),
  subsidy_items: z.object({
    name: z.string(),
    status: z.enum(Constants.public.Enums.subsidy_status),
    version: z.number().int().positive(),
  }).nullable(),
});
type LinkRow = z.infer<typeof linkRowSchema>;

const transactionSchema = z.object({
  id: z.string().uuid(),
  version: z.number().int().positive(),
  date: z.string(),
  amount: z.number().int(),
  description: z.string().nullable(),
  remarks: z.string().nullable(),
  approval_status: z.enum(Constants.public.Enums.approval_status),
  rejected_reason: z.string().nullable(),
  approved_by: z.string().uuid().nullable(),
  approved_at: z.string().nullable(),
  created_by: z.string().uuid().nullable(),
  deleted_at: z.string().nullable(),
  receipt_url: z.string().nullable(),
  financial_account_id: z.string().uuid().nullable(),
  accounting_group_id: z.string().uuid().nullable(),
  transaction_kind: z.string(),
  transfer_id: z.string().uuid().nullable(),
  subsidy_item_id: z.string().uuid().nullable(),
});
type TransactionRead = z.infer<typeof transactionSchema>;

const TRANSACTION_COLUMNS = "id, version, date, amount, description, remarks, approval_status, rejected_reason, approved_by, approved_at, created_by, deleted_at, receipt_url, financial_account_id, accounting_group_id, transaction_kind, transfer_id, subsidy_item_id";

async function readLinks(auth: AuthContext, column: "subsidy_item_id" | "transaction_id", ids: string[], grantOnly: boolean): Promise<LinkRow[]> {
  const rows: LinkRow[] = [];
  for (const chunk of chunks([...new Set(ids)])) {
    for (let from = 0; ; from += PAGE_SIZE) {
      let query = auth.supabase.from("subsidy_item_links")
        .select("id, transaction_id, subsidy_item_id, role, allocated_amount, subsidy_items(name, status, version)")
        .in(column, chunk);
      if (grantOnly) query = query.eq("role", "grant");
      const { data, error } = await query.order("id").range(from, from + PAGE_SIZE - 1);
      if (error) throw new Error("入金の紐付けを取得できませんでした。再読み込みしてください");
      const parsed = z.array(linkRowSchema).safeParse(data ?? []);
      if (!parsed.success) throw new Error("入金の紐付けの形式を確認できませんでした");
      rows.push(...parsed.data);
      if ((data?.length ?? 0) < PAGE_SIZE) break;
    }
  }
  return rows;
}

async function readTransactions(auth: AuthContext, ids: string[]): Promise<Map<string, TransactionRead>> {
  const result = new Map<string, TransactionRead>();
  for (const chunk of chunks([...new Set(ids)])) {
    const { data, error } = await auth.supabase.from("transactions").select(TRANSACTION_COLUMNS).in("id", chunk);
    if (error) throw new Error("入金の取得に失敗しました。再読み込みしてください");
    const parsed = z.array(transactionSchema).safeParse(data ?? []);
    if (!parsed.success) throw new Error("入金の形式を確認できませんでした");
    for (const row of parsed.data) result.set(row.id, row);
  }
  return result;
}

/** Transaction IDs whose rejection came from the admin recording-error correction (確認取消). */
async function readVoidedIds(auth: AuthContext, rejectedIds: string[]): Promise<Set<string> | null> {
  const result = new Set<string>();
  for (const chunk of chunks(rejectedIds)) {
    const { data, error } = await auth.supabase.from("audit_logs").select("record_id")
      .eq("table_name", "transactions").eq("source", "db_rpc")
      .eq("new_data->_rpc->>name", "void_subsidy_grant").in("record_id", chunk);
    // Labels only: an unreadable audit leaves the kind of rejection unknown.
    if (error) return null;
    for (const row of data ?? []) result.add(row.record_id);
  }
  return result;
}

async function readProfileNames(auth: AuthContext, ids: string[]): Promise<Map<string, string>> {
  const names = new Map<string, string>();
  for (const chunk of chunks([...new Set(ids)])) {
    const { data, error } = await auth.supabase.from("profiles").select("id, name").in("id", chunk);
    if (error) return names;
    for (const row of data ?? []) names.set(row.id, row.name);
  }
  return names;
}

async function readWalletMap(auth: AuthContext): Promise<Map<string, GrantWallet>> {
  const wallets = await readGrantWallets(auth);
  return new Map(wallets.map((wallet) => [wallet.id, wallet]));
}

/** A received grant counts only with the same validity rules as the DB aggregate. */
function isValidGrant(tx: TransactionRead, links: readonly LinkRow[]): boolean {
  const total = links.reduce((sum, link) => sum + BigInt(link.allocated_amount), BigInt(0));
  return tx.deleted_at === null && tx.transaction_kind === "income" && tx.amount > 0
    && tx.transfer_id === null && tx.subsidy_item_id === null
    && links.length > 0 && links.every((link) => link.role === "grant")
    && total === BigInt(tx.amount);
}

function entryState(tx: TransactionRead, voided: Set<string> | null): GrantEntryState {
  if (tx.deleted_at !== null) return "deleted";
  if (tx.approval_status === "pending") return "pending";
  if (tx.approval_status === "received") return "received";
  if (tx.approval_status === "rejected") {
    if (!voided) return "rejected";
    return voided.has(tx.id) ? "voided" : "cancelled";
  }
  return "other";
}

function toEntry(
  tx: TransactionRead,
  links: readonly LinkRow[],
  context: { voided: Set<string> | null; names: Map<string, string>; wallets: Map<string, GrantWallet> },
): GrantHistoryEntry {
  const wallet = tx.financial_account_id ? context.wallets.get(tx.financial_account_id) : undefined;
  const allocations: GrantAllocationView[] = [...links]
    .sort((a, b) => a.subsidy_item_id.localeCompare(b.subsidy_item_id))
    .map((link) => ({
      itemId: link.subsidy_item_id,
      name: link.subsidy_items?.name ?? null,
      status: link.subsidy_items?.status ?? null,
      version: link.subsidy_items?.version ?? null,
      allocatedAmount: link.allocated_amount,
    }));
  return {
    transactionId: tx.id,
    version: tx.version,
    date: tx.date,
    amount: tx.amount,
    description: tx.description,
    remarks: tx.remarks,
    approvalStatus: tx.approval_status,
    state: entryState(tx, context.voided),
    rejectedReason: tx.rejected_reason,
    accountingGroupId: tx.accounting_group_id,
    walletId: tx.financial_account_id,
    walletName: wallet?.name ?? null,
    walletActive: wallet?.is_active ?? false,
    createdByName: tx.created_by ? context.names.get(tx.created_by) ?? null : null,
    approvedByName: tx.approved_by ? context.names.get(tx.approved_by) ?? null : null,
    approvedAt: tx.approved_at,
    receiptUrl: tx.receipt_url,
    allocations,
  };
}

/**
 * Grant history and aggregates per linked item (spec 3.5). `statuses` gives
 * each item's current status for the 修正中 rule. Throws on read errors.
 */
export async function readItemGrantSummaries(
  auth: AuthContext,
  items: readonly { id: string; status: string }[],
): Promise<Record<string, ItemGrantSummary>> {
  const result: Record<string, ItemGrantSummary> = Object.fromEntries(items.map((item) => [item.id, {
    available: true, receivedTotal: 0, pendingTotal: 0, confirmedCount: 0, pendingCount: 0,
    historicalLinkCount: 0, correctionInProgress: false, history: [],
  }]));
  if (!items.length) return result;

  const itemLinks = await readLinks(auth, "subsidy_item_id", items.map((item) => item.id), true);
  const transactionIds = [...new Set(itemLinks.map((link) => link.transaction_id))];
  if (!transactionIds.length) return result;

  const [allLinks, transactions] = await Promise.all([
    readLinks(auth, "transaction_id", transactionIds, false),
    readTransactions(auth, transactionIds),
  ]);
  const rejectedIds = [...transactions.values()].filter((tx) => tx.approval_status === "rejected").map((tx) => tx.id);
  const people = [...transactions.values()].flatMap((tx) => [tx.created_by, tx.approved_by]).filter((id): id is string => !!id);
  const [voided, names, wallets] = await Promise.all([
    rejectedIds.length ? readVoidedIds(auth, rejectedIds) : Promise.resolve(new Set<string>()),
    readProfileNames(auth, people),
    readWalletMap(auth),
  ]);

  const linksByTx = new Map<string, LinkRow[]>();
  for (const link of allLinks) linksByTx.set(link.transaction_id, [...(linksByTx.get(link.transaction_id) ?? []), link]);
  const entries = new Map<string, GrantHistoryEntry>();
  for (const [id, tx] of transactions) {
    entries.set(id, toEntry(tx, linksByTx.get(id) ?? [], { voided, names, wallets }));
  }

  const statusById = new Map(items.map((item) => [item.id, item.status]));
  for (const link of itemLinks) {
    const summary = result[link.subsidy_item_id];
    if (!summary) continue;
    const tx = transactions.get(link.transaction_id);
    const entry = entries.get(link.transaction_id);
    const next: ItemGrantSummary = { ...summary, historicalLinkCount: summary.historicalLinkCount + 1 };
    if (!tx || !entry) {
      // RLS hides a contributing transaction: totals cannot be stated (spec 8.4).
      result[link.subsidy_item_id] = { ...next, available: false };
      continue;
    }
    const counted = { ...next, history: [...next.history, entry] };
    if (tx.deleted_at === null && tx.approval_status === "pending") {
      result[link.subsidy_item_id] = { ...counted, pendingTotal: counted.pendingTotal + link.allocated_amount, pendingCount: counted.pendingCount + 1 };
    } else if (tx.approval_status === "received" && isValidGrant(tx, linksByTx.get(tx.id) ?? [])) {
      result[link.subsidy_item_id] = { ...counted, receivedTotal: counted.receivedTotal + link.allocated_amount, confirmedCount: counted.confirmedCount + 1 };
    } else if (tx.approval_status === "received") {
      // Invalid received history is a consult case; never a partial total.
      result[link.subsidy_item_id] = { ...counted, available: false };
    } else {
      result[link.subsidy_item_id] = counted;
    }
  }

  for (const [id, summary] of Object.entries(result)) {
    const history = [...summary.history].sort((a, b) => b.date.localeCompare(a.date) || a.transactionId.localeCompare(b.transactionId));
    result[id] = {
      ...summary,
      history,
      correctionInProgress: summary.available && summary.receivedTotal > 0 && statusById.get(id) !== "paid",
    };
  }
  return result;
}

/** One grant transaction, freshly read, for the dialogs after create or replay. */
export async function readGrantTransaction(auth: AuthContext, transactionId: string): Promise<GrantHistoryEntry | null> {
  const transactions = await readTransactions(auth, [transactionId]);
  const tx = transactions.get(transactionId);
  if (!tx) return null;
  const links = await readLinks(auth, "transaction_id", [transactionId], false);
  if (!links.length || links.some((link) => link.role !== "grant")) return null;
  const [voided, names, wallets] = await Promise.all([
    tx.approval_status === "rejected" ? readVoidedIds(auth, [transactionId]) : Promise.resolve(new Set<string>()),
    readProfileNames(auth, [tx.created_by, tx.approved_by].filter((id): id is string => !!id)),
    readWalletMap(auth),
  ]);
  return toEntry(tx, links, { voided, names, wallets });
}

const walletSchema = z.object({ id: z.string().uuid(), name: z.string(), type: z.string(), is_active: z.boolean() });

/** Wallets with their type metadata (bank / cash / other), in display order. */
export async function readGrantWallets(auth: AuthContext): Promise<GrantWallet[]> {
  const { data, error } = await auth.supabase.from("financial_accounts")
    .select("id, name, type, is_active").order("display_order");
  if (error) throw new Error("財布の取得に失敗しました");
  const parsed = z.array(walletSchema).safeParse(data ?? []);
  if (!parsed.success) throw new Error("財布の形式を確認できませんでした");
  return parsed.data;
}

const candidateSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
  status: z.literal("receipt_submitted"),
  version: z.number().int().positive(),
  accounting_group_id: z.string().uuid(),
  applicant_id: z.string().uuid().nullable(),
  requested_amount: z.number().int(),
  approved_amount: z.number().int().nullable(),
  fiscal_year_id: z.number().int(),
});

/**
 * Items a grant can be registered for (spec 8.2): readable linked items at
 * 領収書提出済 with a filing lock. 会計 sees current-year items only; admins
 * may maintain past years (the RPC then requires a reason).
 */
export async function readGrantCandidates(auth: AuthContext, options: { isAdmin: boolean }): Promise<GrantCandidate[]> {
  let currentYear: number | null = null;
  if (!options.isAdmin) {
    const { data, error } = await auth.supabase.from("fiscal_years").select("year").eq("is_current", true).maybeSingle();
    if (error) throw new Error("年度の取得に失敗しました");
    if (!data) return [];
    currentYear = data.year;
  }
  const rows: z.infer<typeof candidateSchema>[] = [];
  for (let from = 0; ; from += PAGE_SIZE) {
    let query = auth.supabase.from("subsidy_items")
      .select("id, name, status, version, accounting_group_id, applicant_id, requested_amount, approved_amount, fiscal_year_id")
      .eq("ledger_mode", "linked").eq("status", "receipt_submitted").eq("filing_locked", true).is("deleted_at", null);
    if (currentYear !== null) query = query.eq("fiscal_year_id", currentYear);
    const { data, error } = await query.order("id").range(from, from + PAGE_SIZE - 1);
    if (error) throw new Error("入金を登録できる品目の取得に失敗しました");
    const parsed = z.array(candidateSchema).safeParse(data ?? []);
    if (!parsed.success) throw new Error("品目の形式を確認できませんでした");
    rows.push(...parsed.data);
    if ((data?.length ?? 0) < PAGE_SIZE) break;
  }
  const groupIds = [...new Set(rows.flatMap((row) => row.accounting_group_id ? [row.accounting_group_id] : []))];
  const allowedGroups = new Set<string>();
  for (const groupId of groupIds) {
    const { data, error } = await auth.supabase.rpc("can_file_into_group", { p_group_id: groupId });
    if (error) throw new Error("会計グループの登録権限を確認できませんでした");
    if (data) allowedGroups.add(groupId);
  }
  const eligibleRows = rows.filter((row) => row.accounting_group_id && allowedGroups.has(row.accounting_group_id));
  const names = await readProfileNames(auth, eligibleRows.map((row) => row.applicant_id).filter((id): id is string => !!id));
  return eligibleRows.map((row) => ({
    id: row.id,
    name: row.name,
    status: row.status,
    version: row.version,
    accounting_group_id: row.accounting_group_id,
    applicant_name: row.applicant_id ? names.get(row.applicant_id) ?? null : null,
    requested_amount: row.requested_amount,
    approved_amount: row.approved_amount,
    fiscal_year_id: row.fiscal_year_id,
  }));
}
