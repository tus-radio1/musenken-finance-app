import { describe, expect, it } from "vitest";
import type { LedgerTransaction } from "@/lib/ledger";
import { buildTransferPairs } from "@/lib/transfer-pairs";

const leg = (overrides: Partial<LedgerTransaction>): LedgerTransaction => ({
  id: "leg",
  version: 1,
  date: "2026-05-01",
  created_by: null,
  description: "移動",
  amount: 100,
  approval_status: "approved",
  transaction_kind: "transfer",
  transfer_id: "t1",
  ...overrides,
});

describe("buildTransferPairs", () => {
  it("pairs the negative and positive leg by transfer_id", () => {
    const from = leg({ id: "a", amount: -500 });
    const to = leg({ id: "b", amount: 500 });
    const pairs = buildTransferPairs([to, leg({ id: "x", transaction_kind: "expense", transfer_id: null }), from]);
    expect(pairs.size).toBe(1);
    expect(pairs.get("t1")).toEqual({ from, to });
  });

  it("keeps separate transfers separate", () => {
    const rows = [
      leg({ id: "a", amount: -1, transfer_id: "t1" }),
      leg({ id: "b", amount: 1, transfer_id: "t1" }),
      leg({ id: "c", amount: -2, transfer_id: "t2" }),
      leg({ id: "d", amount: 2, transfer_id: "t2" }),
    ];
    expect([...buildTransferPairs(rows).keys()].sort()).toEqual(["t1", "t2"]);
  });

  it.each([
    ["a single leg", [leg({ id: "a", amount: -5 })]],
    ["three legs", [leg({ id: "a", amount: -5 }), leg({ id: "b", amount: 5 }), leg({ id: "c", amount: 5 })]],
    ["two negative legs", [leg({ id: "a", amount: -5 }), leg({ id: "b", amount: -5 })]],
    ["legs that do not cancel", [leg({ id: "a", amount: -5 }), leg({ id: "b", amount: 6 })]],
    ["legs on different dates", [leg({ id: "a", amount: -5 }), leg({ id: "b", amount: 5, date: "2026-05-02" })]],
    ["legs in different groups", [leg({ id: "a", amount: -5, accounting_group_id: "g1" }), leg({ id: "b", amount: 5, accounting_group_id: "g2" })]],
    ["a leg without a version", [leg({ id: "a", amount: -5 }), leg({ id: "b", amount: 5, version: undefined })]],
  ])("gives no pair for %s", (_label, rows) => {
    expect(buildTransferPairs(rows).size).toBe(0);
  });

  it("ignores rows without a transfer_id", () => {
    const rows = [leg({ id: "a", amount: -5, transfer_id: null }), leg({ id: "b", amount: 5, transfer_id: null })];
    expect(buildTransferPairs(rows).size).toBe(0);
  });
});
