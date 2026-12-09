import "server-only";
import { z } from "zod";
import { Constants } from "@/lib/database.types";
import type { AuthContext } from "@/lib/auth/types";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import { readPurchaseLinks } from "@/lib/subsidy-purchase-data";
import { isConfirmedPurchase } from "@/lib/subsidy-purchase";

/**
 * Manager reads for linked items on /subsidies/manage (Issue #90, PR6b).
 * Every read goes through the caller's RLS. Filing snapshots are visible to
 * 会計 / admin only (policy `subsidy_item_filings_select`); a failed read is
 * an error state, never "no filings" or "no purchases".
 */

const PAGE_SIZE = 1000;
const IN_CHUNK = 100;

export type FilingPurchase = {
  transactionId: string;
  date: string | null;
  amount: number;
  description: string | null;
  allocatedAmount: number;
  approvalStatus: string;
  receiptUrl: string | null;
};

export type ItemFiling = {
  id: string;
  filingNo: number;
  filedAt: string;
  filedByName: string | null;
  fromStatus: string;
  reason: string | null;
  totals: {
    confirmedPurchaseTotal: number;
    requestedAmount: number | null;
    approvedAmount: number | null;
    partialPurchase: boolean;
    partialPurchaseConfirmed: boolean;
  };
  purchases: FilingPurchase[];
};

export type LinkedItemPurchase = {
  transactionId: string;
  allocatedAmount: number;
  /** False when RLS hides the transaction or it was deleted. */
  visible: boolean;
  version: number | null;
  date: string | null;
  amount: number | null;
  description: string | null;
  approvalStatus: string | null;
  confirmed: boolean;
  /** Every allocation of this purchase, for the correction dialog. */
  link: TransactionSubsidyLink | null;
};

export type LinkedItemDetail = {
  purchaseLinkCount: number;
  /**
   * Readable grant links of any state (history). Never received evidence:
   * amounts and states come from `readItemGrantSummaries` (PR7).
   */
  grantLinkCount: number;
  purchases: LinkedItemPurchase[];
};

const snapshotSchema = z.object({
  schema_version: z.literal(1),
  purchases: z.array(z.object({
    transaction_id: z.string().uuid(),
    date: z.string().nullable(),
    amount: z.number(),
    description: z.string().nullable(),
    receipt_url: z.string().nullable(),
    approval_status: z.string(),
    allocated_amount: z.number(),
  })),
  totals: z.object({
    confirmed_purchase_total: z.number(),
    requested_amount: z.number().nullable(),
    approved_amount: z.number().nullable(),
    partial_purchase: z.boolean(),
    partial_purchase_confirmed: z.boolean(),
  }),
});

const filingRowSchema = z.object({
  id: z.string().uuid(),
  subsidy_item_id: z.string().uuid(),
  filing_no: z.number().int().positive(),
  filed_at: z.string(),
  filed_by: z.string().uuid(),
  from_status: z.enum(Constants.public.Enums.subsidy_status),
  reason: z.string().nullable(),
  snapshot: snapshotSchema,
});

function chunks<T>(values: readonly T[]): T[][] {
  const result: T[][] = [];
  for (let index = 0; index < values.length; index += IN_CHUNK) result.push(values.slice(index, index + IN_CHUNK));
  return result;
}

async function readProfileNames(auth: AuthContext, ids: string[]): Promise<Map<string, string>> {
  const names = new Map<string, string>();
  for (const chunk of chunks([...new Set(ids)])) {
    const { data, error } = await auth.supabase.from("profiles").select("id, name").in("id", chunk);
    // Names are decoration only; a failed read shows "不明" instead.
    if (error) return names;
    for (const row of data ?? []) names.set(row.id, row.name);
  }
  return names;
}

/**
 * Filing history per item, oldest first. Throws on any read or decode error,
 * so the caller can show an error state instead of an empty history.
 */
export async function readItemFilings(auth: AuthContext, itemIds: string[]): Promise<Record<string, ItemFiling[]>> {
  const rows: z.infer<typeof filingRowSchema>[] = [];
  for (const chunk of chunks(itemIds)) {
    for (let from = 0; ; from += PAGE_SIZE) {
      const { data, error } = await auth.supabase.from("subsidy_item_filings")
        .select("id, subsidy_item_id, filing_no, filed_at, filed_by, from_status, reason, snapshot")
        .in("subsidy_item_id", chunk).order("subsidy_item_id").order("filing_no").range(from, from + PAGE_SIZE - 1);
      if (error) throw new Error("提出記録の取得に失敗しました");
      const parsed = z.array(filingRowSchema).safeParse(data ?? []);
      if (!parsed.success) throw new Error("提出記録の形式を確認できませんでした");
      rows.push(...parsed.data);
      if ((data?.length ?? 0) < PAGE_SIZE) break;
    }
  }
  const names = await readProfileNames(auth, rows.map((row) => row.filed_by));
  const result: Record<string, ItemFiling[]> = Object.fromEntries(itemIds.map((id) => [id, []]));
  for (const row of rows) {
    const filing: ItemFiling = {
      id: row.id,
      filingNo: row.filing_no,
      filedAt: row.filed_at,
      filedByName: names.get(row.filed_by) ?? null,
      fromStatus: row.from_status,
      reason: row.reason,
      totals: {
        confirmedPurchaseTotal: row.snapshot.totals.confirmed_purchase_total,
        requestedAmount: row.snapshot.totals.requested_amount,
        approvedAmount: row.snapshot.totals.approved_amount,
        partialPurchase: row.snapshot.totals.partial_purchase,
        partialPurchaseConfirmed: row.snapshot.totals.partial_purchase_confirmed,
      },
      purchases: row.snapshot.purchases.map((purchase) => ({
        transactionId: purchase.transaction_id,
        date: purchase.date,
        amount: purchase.amount,
        description: purchase.description,
        allocatedAmount: purchase.allocated_amount,
        approvalStatus: purchase.approval_status,
        receiptUrl: purchase.receipt_url,
      })),
    };
    result[row.subsidy_item_id] = [...(result[row.subsidy_item_id] ?? []), filing];
  }
  return result;
}

type LinkRow = { transaction_id: string; subsidy_item_id: string; role: string; allocated_amount: number };
type TransactionRead = {
  id: string; version: number; date: string | null; amount: number; description: string | null;
  approval_status: string | null; approved_by: string | null; approved_at: string | null; deleted_at: string | null;
};

async function readItemLinks(auth: AuthContext, itemIds: string[]): Promise<LinkRow[]> {
  const rows: LinkRow[] = [];
  for (const chunk of chunks(itemIds)) {
    for (let from = 0; ; from += PAGE_SIZE) {
      const { data, error } = await auth.supabase.from("subsidy_item_links")
        .select("id, transaction_id, subsidy_item_id, role, allocated_amount")
        .in("subsidy_item_id", chunk).order("id").range(from, from + PAGE_SIZE - 1);
      if (error) throw new Error("購入の紐付けを取得できませんでした。再読み込みしてください");
      rows.push(...(data ?? []));
      if ((data?.length ?? 0) < PAGE_SIZE) break;
    }
  }
  return rows;
}

async function readTransactions(auth: AuthContext, ids: string[]): Promise<Map<string, TransactionRead>> {
  const result = new Map<string, TransactionRead>();
  for (const chunk of chunks(ids)) {
    const { data, error } = await auth.supabase.from("transactions")
      .select("id, version, date, amount, description, approval_status, approved_by, approved_at, deleted_at")
      .in("id", chunk);
    if (error) throw new Error("購入の取得に失敗しました。再読み込みしてください");
    for (const row of data ?? []) result.set(row.id, row);
  }
  return result;
}

/** Purchases and link counts of linked items, read through RLS. Throws on read errors. */
export async function readLinkedItemDetails(auth: AuthContext, itemIds: string[]): Promise<Record<string, LinkedItemDetail>> {
  const result: Record<string, LinkedItemDetail> = Object.fromEntries(
    itemIds.map((id) => [id, { purchaseLinkCount: 0, grantLinkCount: 0, purchases: [] }]),
  );
  if (!itemIds.length) return result;
  const links = await readItemLinks(auth, itemIds);
  const purchaseTxIds = [...new Set(links.filter((link) => link.role === "purchase").map((link) => link.transaction_id))];
  const [transactions, allocations] = await Promise.all([
    readTransactions(auth, purchaseTxIds),
    readPurchaseLinks(auth, purchaseTxIds),
  ]);
  for (const link of links) {
    const detail = result[link.subsidy_item_id];
    if (!detail) continue;
    if (link.role !== "purchase") {
      result[link.subsidy_item_id] = { ...detail, grantLinkCount: detail.grantLinkCount + 1 };
      continue;
    }
    const tx = transactions.get(link.transaction_id);
    const visible = !!tx && tx.deleted_at === null;
    const purchase: LinkedItemPurchase = {
      transactionId: link.transaction_id,
      allocatedAmount: link.allocated_amount,
      visible,
      version: visible ? tx.version : null,
      date: visible ? tx.date : null,
      amount: visible ? Math.abs(tx.amount) : null,
      description: visible ? tx.description : null,
      approvalStatus: visible ? tx.approval_status : null,
      confirmed: visible && isConfirmedPurchase(tx),
      link: allocations.get(link.transaction_id) ?? null,
    };
    result[link.subsidy_item_id] = {
      ...detail,
      purchaseLinkCount: detail.purchaseLinkCount + 1,
      purchases: [...detail.purchases, purchase],
    };
  }
  return result;
}
