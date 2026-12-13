import { describe, expect, it } from "vitest";
import {
  excludedPurchaseBadgeLabel,
  summarizeConfirmedPurchaseAllocations,
  summarizeTransactionSubsidyLinks,
  type ConfirmedPurchaseAllocationRecord,
  type SubsidyItemLinkRecord,
} from "@/lib/ledger-subsidy";

const link = (overrides: Partial<SubsidyItemLinkRecord>): SubsidyItemLinkRecord => ({
  transaction_id: "tx-1",
  role: "purchase",
  subsidy_item_id: "item-a",
  subsidy_items: { name: "Amplifier", status: "approved" },
  ...overrides,
});

describe("summarizeTransactionSubsidyLinks", () => {
  it("returns an empty map for no links", () => {
    expect(summarizeTransactionSubsidyLinks([]).size).toBe(0);
  });

  it("returns one entry per transaction for a receipt split across two items, ordered by name", () => {
    const result = summarizeTransactionSubsidyLinks([
      link({ subsidy_item_id: "item-b", subsidy_items: { name: "Cable", status: "approved" } }),
      link({ subsidy_item_id: "item-a", subsidy_items: { name: "Amplifier", status: "unexecuted" } }),
    ]);

    expect([...result.keys()]).toEqual(["tx-1"]);
    expect(result.get("tx-1")).toEqual({
      role: "purchase",
      items: [
        { id: "item-a", name: "Amplifier", status: "unexecuted" },
        { id: "item-b", name: "Cable", status: "approved" },
      ],
    });
  });

  it("de-duplicates a repeated item", () => {
    const result = summarizeTransactionSubsidyLinks([link({}), link({})]);

    expect(result.get("tx-1")?.items).toEqual([
      { id: "item-a", name: "Amplifier", status: "approved" },
    ]);
  });

  it("keeps an item hidden by RLS with a null name and status, after visible items", () => {
    const result = summarizeTransactionSubsidyLinks([
      link({ subsidy_item_id: "item-hidden", subsidy_items: null }),
      link({ subsidy_item_id: "item-a" }),
    ]);

    expect(result.get("tx-1")?.items).toEqual([
      { id: "item-a", name: "Amplifier", status: "approved" },
      { id: "item-hidden", name: null, status: null },
    ]);
  });

  it("carries the grant and purchase roles per transaction", () => {
    const result = summarizeTransactionSubsidyLinks([
      link({ transaction_id: "tx-purchase", role: "purchase" }),
      link({ transaction_id: "tx-grant", role: "grant" }),
    ]);

    expect(result.get("tx-purchase")?.role).toBe("purchase");
    expect(result.get("tx-grant")?.role).toBe("grant");
  });

  it("treats a transaction with any non-purchase link as a grant (fail closed for income)", () => {
    const result = summarizeTransactionSubsidyLinks([
      link({ role: "purchase" }),
      link({ subsidy_item_id: "item-b", role: "grant" }),
      link({ transaction_id: "tx-2", role: "unexpected" }),
    ]);

    expect(result.get("tx-1")?.role).toBe("grant");
    expect(result.get("tx-2")?.role).toBe("grant");
  });
});

describe("summarizeConfirmedPurchaseAllocations", () => {
  it("sums only RPC-confirmed allocations separately for each item", () => {
    const records: ConfirmedPurchaseAllocationRecord[] = [
      { subsidy_item_id: "item-a", allocated_amount: 3000, approval_status: "approved", approved_by: null, approved_at: null },
      { subsidy_item_id: "item-a", allocated_amount: 2000, approval_status: "refunded", approved_by: null, approved_at: null },
      { subsidy_item_id: "item-b", allocated_amount: 7000, approval_status: "receipt_received", approved_by: "accountant", approved_at: "2026-12-08T00:00:00Z" },
      { subsidy_item_id: "item-b", allocated_amount: 9000, approval_status: "receipt_received", approved_by: null, approved_at: "2026-12-08T00:00:00Z" },
      { subsidy_item_id: "item-a", allocated_amount: 11000, approval_status: "pending", approved_by: null, approved_at: null },
      { subsidy_item_id: "item-b", allocated_amount: 13000, approval_status: "received", approved_by: "accountant", approved_at: "2026-12-08T00:00:00Z" },
    ];

    expect(summarizeConfirmedPurchaseAllocations(records, ["item-a", "item-b", "item-c"])).toEqual(
      new Map([["item-a", "5000"], ["item-b", "7000"], ["item-c", "0"]]),
    );
  });
});

describe("excludedPurchaseBadgeLabel (issue #215)", () => {
  it.each([
    [["unexecuted"], "支援金対象外（未執行）"],
    [["rejected", "rejected"], "支援金対象外（却下）"],
    [["application_rejected"], "支援金対象外（申請拒否）"],
    [["rejected", "application_rejected"], "支援金対象外"],
    [["unexecuted", "rejected"], "支援金対象外"],
  ])("labels %j as %s", (statuses, label) => {
    expect(excludedPurchaseBadgeLabel(statuses.map((status) => ({ status })))).toBe(label);
  });

  it.each([
    [[]],
    [["rejected", "approved"]],
    [["pending"]],
    [["rejected", null]],
    [["paid"]],
  ])("is null for %j", (statuses) => {
    expect(excludedPurchaseBadgeLabel(statuses.map((status) => ({ status })))).toBeNull();
  });
});
