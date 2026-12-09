import { describe, expect, it, vi } from "vitest";
import type { AuthContext } from "@/lib/auth/types";
import { readGrantCandidates, readItemGrantSummaries } from "@/lib/subsidy-grant-data";
import { createSupabaseMock, eqValue, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));

const ITEM_A = "22222222-2222-4222-8222-222222222222";
const ITEM_B = "33333333-3333-4333-8333-333333333333";
const GROUP = "55555555-5555-4555-8555-555555555555";
const WALLET = "77777777-7777-4777-8777-777777777777";
const ACTOR = "99999999-9999-4999-8999-999999999999";
const TX_PENDING = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const TX_RECEIVED = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const TX_REJECTED = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";

type Link = { transaction_id: string; subsidy_item_id: string; role: "grant" | "purchase"; allocated_amount: number };

function link(transaction_id: string, subsidy_item_id: string, allocated_amount: number, role: Link["role"] = "grant") {
  return {
    id: `${transaction_id}-${subsidy_item_id}`, transaction_id, subsidy_item_id, role, allocated_amount,
    subsidy_items: { name: subsidy_item_id === ITEM_A ? "測定器" : "工具", status: "receipt_submitted", version: 3 },
  };
}

function tx(id: string, amount: number, approval_status: string, overrides: Record<string, unknown> = {}) {
  return {
    id, version: 1, date: "2026-12-01", amount, description: "支援課入金", remarks: null, approval_status, rejected_reason: null,
    approved_by: null, approved_at: null, created_by: ACTOR, deleted_at: null, receipt_url: null, financial_account_id: WALLET,
    accounting_group_id: GROUP, transaction_kind: "income", transfer_id: null, subsidy_item_id: null, ...overrides,
  };
}

function inValues(call: QueryCall): unknown[] {
  return (call.filters.find((filter) => filter.method === "in")?.args[1] as unknown[]) ?? [];
}

function setup(options: { links: ReturnType<typeof link>[]; transactions: ReturnType<typeof tx>[]; voided?: string[]; failTransactions?: boolean }) {
  const resolver = (call: QueryCall): QueryResult => {
    if (call.table === "subsidy_item_links") {
      const column = call.filters.find((filter) => filter.method === "in")?.args[0] as "subsidy_item_id" | "transaction_id";
      const values = inValues(call);
      const grantOnly = eqValue(call, "role") === "grant";
      return { data: options.links.filter((row) => values.includes(row[column]) && (!grantOnly || row.role === "grant")) };
    }
    if (call.table === "transactions") {
      if (options.failTransactions) return { error: { message: "fail" } };
      return { data: options.transactions.filter((row) => inValues(call).includes(row.id)) };
    }
    if (call.table === "audit_logs") return { data: (options.voided ?? []).map((record_id) => ({ record_id })) };
    if (call.table === "profiles") return { data: [{ id: ACTOR, name: "会計担当" }] };
    if (call.table === "financial_accounts") return { data: [{ id: WALLET, name: "銀行口座", type: "bank", is_active: true }] };
    return {};
  };
  const db = createSupabaseMock(resolver);
  return { auth: { supabase: db.client, userId: ACTOR, profileId: ACTOR } as unknown as AuthContext, db };
}

const items = [{ id: ITEM_A, status: "receipt_submitted" }, { id: ITEM_B, status: "paid" }];

describe("readItemGrantSummaries", () => {
  it("returns zero totals without further reads when no grant exists", async () => {
    const { auth, db } = setup({ links: [], transactions: [] });
    const summaries = await readItemGrantSummaries(auth, items);
    expect(summaries[ITEM_A]).toMatchObject({ available: true, receivedTotal: 0, pendingTotal: 0, history: [] });
    expect(db.calls.map((call) => call.table)).toEqual(["subsidy_item_links"]);
  });

  it("separates pending from received per allocation and flags 修正中 only outside 受領済", async () => {
    const { auth } = setup({
      links: [link(TX_PENDING, ITEM_A, 3000), link(TX_RECEIVED, ITEM_A, 4000), link(TX_RECEIVED, ITEM_B, 6000)],
      transactions: [tx(TX_PENDING, 3000, "pending"), tx(TX_RECEIVED, 10000, "received", { approved_by: ACTOR })],
    });
    const summaries = await readItemGrantSummaries(auth, items);
    expect(summaries[ITEM_A]).toMatchObject({ available: true, pendingTotal: 3000, pendingCount: 1, receivedTotal: 4000, confirmedCount: 1, historicalLinkCount: 2, correctionInProgress: true });
    expect(summaries[ITEM_B]).toMatchObject({ receivedTotal: 6000, correctionInProgress: false });
    const received = summaries[ITEM_B].history[0];
    expect(received).toMatchObject({ state: "received", walletName: "銀行口座", createdByName: "会計担当", approvedByName: "会計担当" });
    expect(received.allocations.map((row) => row.allocatedAmount)).toEqual([4000, 6000]);
  });

  it("makes totals unavailable, not zero, when RLS hides a contributing grant", async () => {
    const { auth } = setup({ links: [link(TX_RECEIVED, ITEM_A, 5000)], transactions: [] });
    const summaries = await readItemGrantSummaries(auth, items);
    expect(summaries[ITEM_A].available).toBe(false);
    expect(summaries[ITEM_B].available).toBe(true);
  });

  it("never counts an invalid received grant as a partial total", async () => {
    const { auth } = setup({ links: [link(TX_RECEIVED, ITEM_A, 4000)], transactions: [tx(TX_RECEIVED, 5000, "received")] });
    expect((await readItemGrantSummaries(auth, items))[ITEM_A]).toMatchObject({ available: false });
  });

  it("keeps rejected grants as history only and labels the admin correction", async () => {
    const { auth } = setup({
      links: [link(TX_REJECTED, ITEM_A, 5000), link(TX_RECEIVED, ITEM_A, 5000)],
      transactions: [tx(TX_REJECTED, 5000, "rejected", { rejected_reason: "重複" }), tx(TX_RECEIVED, 5000, "rejected", { date: "2026-12-05" })],
      voided: [TX_RECEIVED],
    });
    const summary = (await readItemGrantSummaries(auth, items))[ITEM_A];
    expect(summary).toMatchObject({ available: true, receivedTotal: 0, pendingTotal: 0, historicalLinkCount: 2, correctionInProgress: false });
    expect(summary.history.map((entry) => [entry.transactionId, entry.state])).toEqual([[TX_RECEIVED, "voided"], [TX_REJECTED, "cancelled"]]);
  });

  it("throws on a failed read instead of returning zero totals", async () => {
    const { auth } = setup({ links: [link(TX_PENDING, ITEM_A, 3000)], transactions: [], failTransactions: true });
    await expect(readItemGrantSummaries(auth, items)).rejects.toThrow();
  });
});

describe("readGrantCandidates", () => {
  function candidateDb(rows: unknown[], canFile = true) {
    const db = createSupabaseMock((call) => {
      if (call.table === "can_file_into_group") return { data: canFile };
      if (call.table === "fiscal_years") return { data: { year: 2026 } };
      if (call.table === "subsidy_items") return { data: rows };
      if (call.table === "profiles") return { data: [{ id: ACTOR, name: "申請者" }] };
      return {};
    });
    return { db, auth: { supabase: db.client } as unknown as AuthContext };
  }
  const row = { id: ITEM_A, name: "測定器", status: "receipt_submitted", version: 3, accounting_group_id: GROUP, applicant_id: ACTOR, requested_amount: 15000, approved_amount: 10000, fiscal_year_id: 2026 };

  it("limits 会計 to the current fiscal year of filed linked items", async () => {
    const { db, auth } = candidateDb([row]);
    const candidates = await readGrantCandidates(auth, { isAdmin: false });
    expect(candidates).toEqual([{
      id: ITEM_A, name: "測定器", status: "receipt_submitted", version: 3, accounting_group_id: GROUP,
      applicant_name: "申請者", requested_amount: 15000, approved_amount: 10000, fiscal_year_id: 2026,
    }]);
    const query = db.calls.find((call) => call.table === "subsidy_items");
    expect(query && eqValue(query, "fiscal_year_id")).toBe(2026);
    expect(query && eqValue(query, "filing_locked")).toBe(true);
    expect(query && eqValue(query, "ledger_mode")).toBe("linked");
  });

  it("lets admins see past years", async () => {
    const { db, auth } = candidateDb([{ ...row, fiscal_year_id: 2025 }]);
    expect(await readGrantCandidates(auth, { isAdmin: true })).toHaveLength(1);
    const query = db.calls.find((call) => call.table === "subsidy_items");
    expect(query && eqValue(query, "fiscal_year_id")).toBeUndefined();
    expect(db.calls.some((call) => call.table === "fiscal_years")).toBe(false);
  });

  it("excludes candidates in a group where the actor cannot file", async () => {
    const { auth } = candidateDb([row], false);
    expect(await readGrantCandidates(auth, { isAdmin: false })).toEqual([]);
  });

  it("rejects malformed rows", async () => {
    const { auth } = candidateDb([{ ...row, status: "paid" }]);
    await expect(readGrantCandidates(auth, { isAdmin: true })).rejects.toThrow();
  });
});
