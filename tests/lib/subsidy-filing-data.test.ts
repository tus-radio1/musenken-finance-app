import { beforeEach, describe, expect, it, vi } from "vitest";
import type { AuthContext } from "@/lib/auth/types";
import { createSupabaseMock, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));
const { readItemFilings, readLinkedItemDetails } = await import("@/lib/subsidy-filing-data");
const { auditRecordSummary } = await import("@/lib/audit-log-display");

const ITEM = "11111111-1111-4111-8111-111111111111";
const TX = "22222222-2222-4222-8222-222222222222";
const HIDDEN_TX = "33333333-3333-4333-8333-333333333333";
const GRANT_TX = "44444444-4444-4444-8444-444444444444";
const ACTOR = "55555555-5555-4555-8555-555555555555";
const FILING = "66666666-6666-4666-8666-666666666666";

const snapshot = {
  schema_version: 1,
  item: { id: ITEM },
  purchases: [{
    transaction_id: TX, transaction_version: 3, date: "2026-11-20", fiscal_year_id: 2026, amount: 15000,
    description: "[支援金] 測定器", receipt_url: `${ACTOR}/r.pdf`, approval_status: "approved", approved_by: ACTOR,
    approved_at: "2026-11-21T00:00:00Z", created_by: ACTOR, financial_account_id: ACTOR, allocated_amount: 12000,
    actual_quantity: null, actual_unit_price: null, purchase_note: null,
  }],
  totals: { confirmed_purchase_total: 12000, requested_amount: 15000, approved_amount: 10000, partial_purchase: true, partial_purchase_confirmed: true },
  previous_filing_id: null,
};

let tables: Record<string, QueryResult>;
let db: ReturnType<typeof createSupabaseMock>;
const auth = () => ({ supabase: db.client, userId: ACTOR, profileId: ACTOR }) as unknown as AuthContext;

beforeEach(() => {
  tables = {
    subsidy_item_filings: { data: [{
      id: FILING, subsidy_item_id: ITEM, filing_no: 1, filed_at: "2026-12-08T03:00:00Z", filed_by: ACTOR,
      from_status: "receipt_received", reason: null, snapshot,
    }] },
    profiles: { data: [{ id: ACTOR, name: "会計担当" }] },
    subsidy_item_links: { data: [] },
    transactions: { data: [] },
  };
  db = createSupabaseMock((call: QueryCall) => tables[call.table] ?? {});
});

describe("readItemFilings", () => {
  it("returns decoded filing history with the filer name", async () => {
    const result = await readItemFilings(auth(), [ITEM]);
    expect(result[ITEM]).toEqual([expect.objectContaining({
      filingNo: 1, filedByName: "会計担当", fromStatus: "receipt_received",
      totals: expect.objectContaining({ confirmedPurchaseTotal: 12000, partialPurchaseConfirmed: true }),
      purchases: [expect.objectContaining({ transactionId: TX, allocatedAmount: 12000, receiptUrl: `${ACTOR}/r.pdf` })],
    })]);
  });

  it("is an error, never an empty history, when the read or the snapshot fails", async () => {
    tables.subsidy_item_filings = { error: { code: "42501", message: "denied" } };
    await expect(readItemFilings(auth(), [ITEM])).rejects.toThrow();
    tables.subsidy_item_filings = { data: [{ id: FILING, subsidy_item_id: ITEM, filing_no: 1, filed_at: "x", filed_by: ACTOR, from_status: "receipt_received", reason: null, snapshot: { schema_version: 2 } }] };
    await expect(readItemFilings(auth(), [ITEM])).rejects.toThrow();
  });

  it("keeps items without filings as an empty list", async () => {
    tables.subsidy_item_filings = { data: [] };
    expect(await readItemFilings(auth(), [ITEM])).toEqual({ [ITEM]: [] });
  });
});

describe("readLinkedItemDetails", () => {
  it("counts links by role and marks hidden purchases unavailable", async () => {
    tables.subsidy_item_links = { data: [
      { id: "1", transaction_id: TX, subsidy_item_id: ITEM, role: "purchase", allocated_amount: 12000 },
      { id: "2", transaction_id: HIDDEN_TX, subsidy_item_id: ITEM, role: "purchase", allocated_amount: 1000 },
      { id: "3", transaction_id: GRANT_TX, subsidy_item_id: ITEM, role: "grant", allocated_amount: 10000 },
    ] };
    tables.transactions = { data: [{ id: TX, version: 4, date: "2026-11-20", amount: -15000, description: "測定器", approval_status: "refunded", approved_by: ACTOR, approved_at: "x", deleted_at: null }] };
    const detail = (await readLinkedItemDetails(auth(), [ITEM]))[ITEM];
    expect(detail).toMatchObject({ purchaseLinkCount: 2, grantLinkCount: 1 });
    expect(detail.purchases[0]).toMatchObject({ transactionId: TX, visible: true, version: 4, amount: 15000, confirmed: true });
    expect(detail.purchases[1]).toMatchObject({ transactionId: HIDDEN_TX, visible: false, version: null, allocatedAmount: 1000 });
  });

  it("throws when the link read fails so the page shows an error state", async () => {
    tables.subsidy_item_links = { error: { code: "XX000", message: "boom" } };
    await expect(readLinkedItemDetails(auth(), [ITEM])).rejects.toThrow();
  });
});

describe("audit summaries for PR6 operations", () => {
  it("labels linked filing transitions and admin corrections", () => {
    const filing = auditRecordSummary("subsidy_items", { status: "receipt_received", name: "測定器" }, {
      status: "receipt_submitted", _rpc: { name: "set_subsidy_status", transition_class: "allow", ledger_mode: "linked", filing_no: 2, partial_purchase_confirmed: true },
    }, ITEM);
    expect(filing).toBe("測定器 / 領収書受領済 → 領収書提出済 / 通常 / 提出記録 第2回 / 一部購入を確認");
    const withInput = (rpc: Record<string, unknown>) => auditRecordSummary("subsidy_items", { status: "receipt_received", name: "測定器" }, {
      status: "receipt_submitted", _rpc: { name: "set_subsidy_status", transition_class: "allow", ledger_mode: "linked", ...rpc },
    }, ITEM);
    // 6c rows: the acknowledgement actually given decides the label.
    expect(withInput({ partial_purchase_confirmed: true, partial_purchase_confirmed_input: true })).toContain("一部購入を確認");
    expect(withInput({ partial_purchase_confirmed: true, partial_purchase_confirmed_input: null })).not.toContain("一部購入を確認");
    expect(withInput({ partial_purchase_confirmed: false, partial_purchase_confirmed_input: true })).toContain("一部購入を確認");
    // Older rows carry only the effective flag.
    expect(withInput({ partial_purchase_confirmed: true })).toContain("一部購入を確認");
    expect(withInput({ partial_purchase_confirmed: false })).not.toContain("一部購入を確認");
    const correction = auditRecordSummary("transactions", { allocations: [{ subsidy_item_id: ITEM }] }, {
      allocations: [], _rpc: { name: "correct_linked_purchase_allocation", reason: "誤紐付け", self_involved: true },
    }, TX);
    expect(correction).toBe("返金済み購入の紐付け訂正（管理者） / 理由: 誤紐付け / 購入内訳の変更 / 本人が関係する訂正");
  });
});
