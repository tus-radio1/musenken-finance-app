import { describe, expect, it } from "vitest";
import { Constants } from "@/lib/database.types";
import { allocationTotal, purchaseRemainder, isConfirmedPurchase, purchaseAllocationSchema, purchaseSchema, purchaseAllocationsSchema, recordSubsidyPurchaseSchema, updateLinkedPurchaseSchema, decideLinkedPurchaseSchema, purchaseErrorKey, purchaseErrorMessage, PURCHASE_ERROR_MESSAGES, purchaseResultSchema, purchaseExpectations, isPurchaseSubmission, purchaseAllocationsSubmittable, linkHasPreApprovalItem, PRE_APPROVAL_LINK_NOTICE, unlinkSubsidyPurchaseSchema, unlinkItemBlockReason, UNLINK_ERROR_MESSAGES, PURCHASE_OPERATIONS } from "@/lib/subsidy-purchase";

const id = "11111111-1111-4111-8111-111111111111";
const other = "22222222-2222-4222-8222-222222222222";
const allocation = { subsidy_item_id: id, allocated_amount: 12000 };
const purchase = { date: "2026-12-08", amount: 15000, accounting_group_id: other, description: "測定器", receipt_url: `${id}/receipt.pdf`, remarks: null };
const expected = [{ id, status: "approved", version: 1 }];

describe("purchase input schemas", () => {
  it.each([0, -1, 1.5, 2147483648, NaN, Infinity, "1000"])("rejects invalid yen %s", (amount) => {
    expect(purchaseSchema.safeParse({ ...purchase, amount }).success).toBe(false);
    expect(purchaseAllocationSchema.safeParse({ ...allocation, allocated_amount: amount }).success).toBe(false);
  });
  it.each([1, 2147483647])("accepts integer-yen boundary %s", (amount) => expect(purchaseSchema.safeParse({ ...purchase, amount }).success).toBe(true));
  it.each([0, -1, 0.0001, 1.2345, 1000000000])("rejects invalid quantity %s", (actual_quantity) => expect(purchaseAllocationSchema.safeParse({ ...allocation, actual_quantity }).success).toBe(false));
  it.each([0.001, 1.234, 999999999.999])("accepts numeric(12,3) quantity %s", (actual_quantity) => expect(purchaseAllocationSchema.safeParse({ ...allocation, actual_quantity }).success).toBe(true));
  it("checks notes, unit prices, strict keys and calendar dates", () => {
    expect(purchaseAllocationSchema.safeParse({ ...allocation, purchase_note: "a".repeat(500), actual_unit_price: 0 }).success).toBe(true);
    expect(purchaseAllocationSchema.safeParse({ ...allocation, purchase_note: "a".repeat(501) }).success).toBe(false);
    expect(purchaseAllocationSchema.safeParse({ ...allocation, actual_unit_price: 1.5 }).success).toBe(false);
    expect(purchaseSchema.safeParse({ ...purchase, approved_by: id }).success).toBe(false);
    expect(purchaseSchema.safeParse({ ...purchase, financial_account_id: null }).success).toBe(false);
    expect(purchaseSchema.safeParse({ ...purchase, date: "2026-02-30" }).success).toBe(false);
    expect(purchaseSchema.safeParse({ ...purchase, receipt_url: "https://example.com/a" }).success).toBe(false);
  });
  it("requires unique nonempty complete allocations and exact create expectations", () => {
    expect(purchaseAllocationsSchema.safeParse([]).success).toBe(false);
    expect(purchaseAllocationsSchema.safeParse([allocation, allocation]).success).toBe(false);
    const input = { transaction_id: other, purchase, allocations: [allocation], expected_items: expected };
    expect(recordSubsidyPurchaseSchema.safeParse(input).success).toBe(true);
    expect(recordSubsidyPurchaseSchema.safeParse({ ...input, expected_items: [{ ...expected[0], id: other }] }).success).toBe(false);
    expect(recordSubsidyPurchaseSchema.safeParse({ ...input, purchase: { ...purchase, amount: 11000 } }).success).toBe(false);
  });
  it("permits retain-allocation updates but refuses group/type/approval patches and missing reject reasons", () => {
    const input = { transaction_id: other, expected_tx_version: 1, expected_items: expected, reason: null };
    expect(updateLinkedPurchaseSchema.safeParse({ ...input, changes: {}, allocations: null }).success).toBe(true);
    expect(updateLinkedPurchaseSchema.safeParse({ ...input, changes: { receipt_url: "https://legacy.example/receipt.pdf" }, allocations: null }).success).toBe(true);
    for (const changes of [{ accounting_group_id: id }, { approval_status: "approved" }, { transaction_kind: "income" }, { receipt_url: null }]) {
      expect(updateLinkedPurchaseSchema.safeParse({ ...input, changes, allocations: null }).success).toBe(false);
    }
    expect(decideLinkedPurchaseSchema.safeParse({ ...input, decision: "reject", financial_account_id: null, receipt_confirmations: [] }).success).toBe(false);
  });
});

describe("purchase totals and confirmed states", () => {
  it("uses actual allocation without a requested/approved cap and computes mixed-receipt remainder", () => {
    expect(allocationTotal([allocation])).toBe(12000);
    expect(purchaseRemainder(15000, [allocation])).toBe(3000);
    expect(allocationTotal([{ allocated_amount: 2147483647 }, { allocated_amount: 2147483647 }])).toBe(4294967294);
    expect(purchaseRemainder(10000, [allocation])).toBe(-2000);
  });
  it.each(Constants.public.Enums.approval_status)("explicitly classifies %s with and without approval evidence", (approval_status) => {
    expect(isConfirmedPurchase({ approval_status })).toBe(["approved", "refunded"].includes(approval_status));
    expect(isConfirmedPurchase({ approval_status, approved_by: id, approved_at: "2026-12-08T00:00:00Z" })).toBe(["approved", "refunded", "accepted", "receipt_received"].includes(approval_status));
    expect(isConfirmedPurchase({ approval_status, approved_by: id })).toBe(["approved", "refunded"].includes(approval_status));
  });
  it("never makes up versions for hidden item endpoints", () => {
    expect(purchaseExpectations({ role: "purchase", items: [{ id, status: null, name: null }] })).toBeNull();
  });
  it("rejects malformed RPC result payloads", () => {
    expect(purchaseResultSchema.safeParse({ transaction_id: id }).success).toBe(false);
  });
});

describe("purchase error mapping", () => {
  it.each(Object.entries(PURCHASE_ERROR_MESSAGES))("maps %s to the binding Japanese text", (key, message) => {
    const mapped = purchaseErrorKey({ code: "42501", message: key });
    expect(purchaseErrorMessage(mapped)).toBe(message);
  });
  it("hides raw SQL and translates PR4 invariant failures", () => {
    expect(purchaseErrorKey({ code: "XX000", message: "private SQL data" })).toBe("unknown");
    expect(purchaseErrorMessage("unknown")).not.toContain("SQL");
    expect(purchaseErrorMessage(purchaseErrorKey({ code: "23514" }))).toBe("購入内訳の整合性を確認できませんでした。再読み込みしてください");
  });
});

it("aggregates only confirmed and pending nondeleted purchase allocations", async () => {
  const { aggregatePurchaseAllocations } = await import("@/lib/subsidy-purchase");
  expect(aggregatePurchaseAllocations([
    { allocated_amount: 12000, approval_status: "approved" },
    { allocated_amount: 2000, approval_status: "refunded" },
    { allocated_amount: 3000, approval_status: "pending" },
    { allocated_amount: 9000, approval_status: "rejected" },
    { allocated_amount: 1000, approval_status: "approved", deleted_at: "2026-12-08" },
    { allocated_amount: 1000, approval_status: "received" },
    { allocated_amount: 1000, approval_status: "accepted" },
    { allocated_amount: 1000, approval_status: "receipt_received", approved_by: id, approved_at: "2026-12-08" },
  ])).toEqual({ confirmed: 15000, pending: 3000 });
});

describe("submit-time helpers used by the 経費申請 form", () => {
  it("routes to a purchase only when linked or any allocation exists", () => {
    expect(isPurchaseSubmission(false, [])).toBe(false); // createTransaction
    expect(isPurchaseSubmission(false, [allocation])).toBe(true); // recordSubsidyPurchase
    expect(isPurchaseSubmission(true, [])).toBe(true); // updateLinkedPurchase path
  });

  it("accepts valid allocations within the receipt amount", () => {
    expect(purchaseAllocationsSubmittable([allocation], 15000)).toBe(true);
    expect(purchaseAllocationsSubmittable([allocation], 12000)).toBe(true);
    expect(purchaseAllocationsSubmittable([allocation, { subsidy_item_id: other, allocated_amount: 3000 }], 15000)).toBe(true);
  });

  it("blocks a blank (0) amount, which is what a freshly ticked item holds", () => {
    expect(purchaseAllocationsSubmittable([{ subsidy_item_id: id, allocated_amount: 0 }], 15000)).toBe(false);
    expect(purchaseAllocationsSubmittable([allocation, { subsidy_item_id: other, allocated_amount: 0 }], 15000)).toBe(false);
  });

  it("blocks over-allocation, negative, fractional and duplicate rows", () => {
    expect(purchaseAllocationsSubmittable([allocation], 11999)).toBe(false);
    expect(purchaseAllocationsSubmittable([{ subsidy_item_id: id, allocated_amount: -5 }], 15000)).toBe(false);
    expect(purchaseAllocationsSubmittable([{ subsidy_item_id: id, allocated_amount: 1.5 }], 15000)).toBe(false);
    expect(purchaseAllocationsSubmittable([allocation, allocation], 99999)).toBe(false);
  });

  it("blocks an empty list (the form never submits it as a purchase without a linked edit)", () => {
    expect(purchaseAllocationsSubmittable([], 15000)).toBe(false);
  });
});

describe("pre-approval links (issue #215)", () => {
  it("detects a linked item before the review", () => {
    expect(linkHasPreApprovalItem({ items: [{ id, name: "A", status: "approved" }] })).toBe(false);
    expect(linkHasPreApprovalItem({ items: [{ id, name: "A", status: "approved" }, { id: other, name: "B", status: "application_in_progress" }] })).toBe(true);
    expect(linkHasPreApprovalItem({ items: [{ id, name: "A", status: "pending" }] })).toBe(true);
    expect(linkHasPreApprovalItem({ items: [{ id, name: null, status: null }] })).toBe(false);
    expect(linkHasPreApprovalItem({ items: [{ id, name: "A", status: "rejected" }] })).toBe(false);
  });
  it("words the notice for the person deciding the purchase", () => {
    expect(PRE_APPROVAL_LINK_NOTICE).toBe("審査前の支援金品目を含みます。支援金が出なかった場合、この購入は部費で負担します");
  });
  it("maps the linked-content lock for purchase actions", () => {
    expect(purchaseErrorKey({ code: "42501", message: "subsidy_item_linked_content_locked" })).toBe("subsidy_item_linked_content_locked");
    expect(purchaseErrorMessage("subsidy_item_linked_content_locked")).toContain("申請額は審査通過前のみ変更できます");
  });
});

describe("unlink_subsidy_purchase (issue #215 B2)", () => {
  const input = { transaction_id: other, expected_tx_version: 2, expected_items: expected, reason: null };
  it("accepts a null or trimmed reason and rejects unknown keys, a missing version and empty expectations", () => {
    expect(unlinkSubsidyPurchaseSchema.safeParse(input).success).toBe(true);
    expect(unlinkSubsidyPurchaseSchema.parse({ ...input, reason: "  重複  " }).reason).toBe("重複");
    expect(unlinkSubsidyPurchaseSchema.safeParse({ ...input, reason: "x".repeat(1001) }).success).toBe(false);
    expect(unlinkSubsidyPurchaseSchema.safeParse({ ...input, allocations: [] }).success).toBe(false);
    expect(unlinkSubsidyPurchaseSchema.safeParse({ ...input, expected_tx_version: 0 }).success).toBe(false);
    expect(unlinkSubsidyPurchaseSchema.safeParse({ ...input, expected_items: [] }).success).toBe(false);
    expect(unlinkSubsidyPurchaseSchema.safeParse({ ...input, reason: undefined }).success).toBe(false);
  });
  it("is a known purchase operation, so its RPC result is accepted", () => {
    expect(PURCHASE_OPERATIONS).toContain("unlink_subsidy_purchase");
    const result = { schema_version: 1, operation: "unlink_subsidy_purchase", transaction_id: id, transaction_version: 3, approval_status: "approved",
      items: expected, noop: false, replayed: false, old_receipt_url: "a/r.jpg", new_receipt_url: "a/r.jpg" };
    expect(purchaseResultSchema.safeParse(result).success).toBe(true);
  });
  it.each([
    ["unexecuted", "再開"],
    ["receipt_received", "審査通過に戻して"],
    ["receipt_submitted", "提出済み"],
    ["paid", "提出済み"],
  ])("explains in advance that a %s item blocks the unlink", (status, text) => {
    expect(unlinkItemBlockReason({ items: [{ id, name: "a", status: "approved" }, { id: other, name: "b", status }] })).toContain(text);
  });
  it.each(["pending", "accounting_received", "application_in_progress", "approved", "rejected", "application_rejected", null])(
    "does not block on a %s item", (status) => expect(unlinkItemBlockReason({ items: [{ id, name: "a", status }] })).toBeNull());
  it("has Japanese text for every refusal it overrides, all of them real purchase error keys", () => {
    for (const [key, text] of Object.entries(UNLINK_ERROR_MESSAGES)) {
      expect(Object.hasOwn(PURCHASE_ERROR_MESSAGES, key)).toBe(true);
      expect(text).toMatch(/[ぁ-んァ-ン一-龥]/);
    }
  });
});
