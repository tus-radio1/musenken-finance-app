import { describe, expect, it } from "vitest";
import {
  summarizeTransactionSubsidyLinks,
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
