import { describe, expect, it } from "vitest";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import type { EligiblePurchaseItem } from "@/lib/subsidy-purchase";
import {
  addCorrectionRow,
  buildCorrectionAllocations,
  buildCorrectionExpected,
  classifyCorrectionFailure,
  correctionInputKey,
  initialCorrectionRows,
  parseCorrectionYen,
} from "@/lib/subsidy-correction-form";

// Correction dialog rules (spec 9.3, review T1/N1): the add-item flow builds
// the expected items from the server candidates, unlink-all is a valid empty
// set, any input change produces a new preview key, and conflicts / uncertain
// outcomes are classified for refresh or blocking.

const CURRENT = "11111111-1111-4111-8111-111111111111";
const CANDIDATE = "22222222-2222-4222-8222-222222222222";
const link: TransactionSubsidyLink = {
  role: "purchase",
  items: [{ id: CURRENT, name: "測定器", status: "unexecuted", version: 4, allocated_amount: 12000,
    actual_quantity: 2, actual_unit_price: 6000, purchase_note: "メモ" }],
};
const candidates: EligiblePurchaseItem[] = [{
  id: CANDIDATE, name: "工具", status: "approved", version: 7,
  accounting_group_id: "33333333-3333-4333-8333-333333333333", requested_amount: 5000, approved_amount: 5000,
}];

describe("correction rows", () => {
  it("starts from the current allocation and keeps the recorded details of kept rows", () => {
    const rows = initialCorrectionRows(link);
    expect(rows).toEqual([{ itemId: CURRENT, name: "測定器", amount: "12000", base: expect.objectContaining({ actual_quantity: 2 }) }]);
    expect(buildCorrectionAllocations([{ ...rows[0], amount: "10000" }])).toEqual([{
      subsidy_item_id: CURRENT, allocated_amount: 10000, actual_quantity: 2, actual_unit_price: 6000, purchase_note: "メモ",
    }]);
  });

  it("treats an empty row set as unlink-all with the current items still expected", () => {
    expect(buildCorrectionAllocations([])).toEqual([]);
    expect(buildCorrectionExpected(link, [], [])).toEqual([{ id: CURRENT, status: "unexecuted", version: 4 }]);
  });

  it("adds a candidate item and expects it with the candidate's status and version", () => {
    const removed = initialCorrectionRows(link).filter((row) => row.itemId !== CURRENT);
    const added = addCorrectionRow(removed, candidates, CANDIDATE);
    expect(added).toEqual([{ itemId: CANDIDATE, name: "工具", amount: "", base: null }]);
    // The amount is required before a request can be built.
    expect(buildCorrectionAllocations(added)).toBeNull();
    const filled = [{ ...added[0], amount: "5000" }];
    expect(buildCorrectionAllocations(filled)).toEqual([{ subsidy_item_id: CANDIDATE, allocated_amount: 5000 }]);
    expect(buildCorrectionExpected(link, filled, candidates)).toEqual([
      { id: CURRENT, status: "unexecuted", version: 4 },
      { id: CANDIDATE, status: "approved", version: 7 },
    ]);
  });

  it("ignores unknown or duplicate additions and refuses rows without an authoritative version", () => {
    const rows = initialCorrectionRows(link);
    expect(addCorrectionRow(rows, candidates, "unknown")).toBe(rows);
    expect(addCorrectionRow(rows, [...candidates, { ...candidates[0], id: CURRENT }], CURRENT)).toBe(rows);
    expect(buildCorrectionExpected(link, [...rows, { itemId: "stray", name: "x", amount: "1", base: null }], candidates)).toBeNull();
    expect(buildCorrectionExpected({ ...link, items: [{ ...link.items[0], version: undefined }] }, rows, candidates)).toBeNull();
  });

  it("accepts only positive integer yen within the integer range", () => {
    expect(parseCorrectionYen("1")).toBe(1);
    expect(parseCorrectionYen("2147483647")).toBe(2147483647);
    for (const value of ["", " ", "0", "-1", "1.5", "2147483648", "abc"]) expect(parseCorrectionYen(value)).toBeNull();
  });
});

describe("correction preview key", () => {
  const allocations = [{ subsidy_item_id: CURRENT, allocated_amount: 12000 }];
  const expected = [{ id: CURRENT, status: "unexecuted" as const, version: 4 }];
  const key = correctionInputKey({ allocations, expected, reason: "理由", version: 3 });

  it("ignores surrounding whitespace of the reason only", () => {
    expect(correctionInputKey({ allocations, expected, reason: " 理由 ", version: 3 })).toBe(key);
  });

  it("changes with the allocation, the expected items, the reason and the transaction version", () => {
    expect(correctionInputKey({ allocations: [], expected, reason: "理由", version: 3 })).not.toBe(key);
    expect(correctionInputKey({ allocations, expected: [{ ...expected[0], version: 5 }], reason: "理由", version: 3 })).not.toBe(key);
    expect(correctionInputKey({ allocations, expected, reason: "別の理由", version: 3 })).not.toBe(key);
    expect(correctionInputKey({ allocations, expected, reason: "理由", version: 4 })).not.toBe(key);
  });
});

describe("correction failures", () => {
  it("refreshes on either conflict key", () => {
    expect(classifyCorrectionFailure({ errorKey: "subsidy_purchase_conflict" })).toBe("refresh");
    expect(classifyCorrectionFailure({ errorKey: "subsidy_status_conflict", uncertain: false })).toBe("refresh");
  });

  it("blocks further attempts when the outcome of an execution is unknown", () => {
    expect(classifyCorrectionFailure({ errorKey: "unknown", uncertain: true })).toBe("uncertain");
  });

  it("shows every other error in the dialog", () => {
    expect(classifyCorrectionFailure({ errorKey: "unknown", uncertain: false })).toBe("show");
    expect(classifyCorrectionFailure({ errorKey: "subsidy_purchase_locked" })).toBe("show");
    expect(classifyCorrectionFailure({})).toBe("show");
  });
});
