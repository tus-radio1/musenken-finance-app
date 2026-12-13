import { describe, expect, it } from "vitest";
import {
  SUBSIDY_STATUS_WARNINGS,
  decodeSubsidyStatusResult,
  getLinkedSubsidyStatusTargetRestriction,
  getSubsidyItemGuardMessage,
  getSubsidyStatusErrorKey,
  getSubsidyStatusTargetRestriction,
  mapSubsidyStatusError,
  mapSubsidyStatusWarning,
  subsidyStatusBlockerMessage,
  type LinkedStatusContext,
  type SubsidyStatus,
} from "@/lib/subsidy-status";

const ID = "44444444-4444-4444-8444-444444444444";

/** A committed linked C -> S filing, shaped exactly like the 6a RPC output. */
const linkedFiling = {
  schema_version: 1,
  id: ID,
  ledger_mode: "linked",
  from: "receipt_received",
  to: "receipt_submitted",
  version: 7,
  result_version: 8,
  class: "allow",
  can_execute: true,
  dry_run: false,
  applied: true,
  idempotent: false,
  reason_required: false,
  effective_approved_amount: 10000,
  effects: {
    transactions: "unchanged",
    amount_fields: "preserved",
    receipt_fields: "preserved",
    filing_locked_before: false,
    filing_locked_after: true,
    legacy_ledger_may_change: false,
    filing_snapshot: "created",
  },
  warnings: ["linked_purchases_preserved", "partial_purchase", "filing_lock_set", "filing_snapshot_recorded"],
  blockers: [],
  linked: {
    purchase_link_count: 2, confirmed_count: 1, confirmed_total: 9000, pending_count: 0,
    invalid_count: 0, rejected_count: 1, requested_amount: 12000, approved_amount: 10000,
    partial_purchase: true, partial_acknowledgement_required: false, grant_link_count: 0,
    filing_count: 0, next_filing_no: 1,
  },
};

describe("linked status results (review finding S3)", () => {
  it("accepts a committed linked result with every PR6 field instead of reporting a failure", () => {
    const decoded = decodeSubsidyStatusResult(linkedFiling);
    expect(decoded?.applied).toBe(true);
    expect(decoded?.effects.filing_snapshot).toBe("created");
    expect(decoded?.linked?.next_filing_no).toBe(1);
  });

  it("accepts every warning key and the partial acknowledgement blocker field", () => {
    const linkedWarnings = [
      "linked_purchases_preserved", "partial_purchase", "filing_lock_set", "filing_snapshot_recorded",
      "filing_lock_retained", "linked_purchases_counted_as_group_expense", "linked_pending_purchases_remain", "reopen_item",
    ];
    const decoded = decodeSubsidyStatusResult({
      ...linkedFiling,
      can_execute: false,
      applied: false,
      warnings: linkedWarnings,
      blockers: [
        { code: "subsidy_purchase_confirmation_incomplete", field: null },
        { code: "subsidy_purchase_partial_confirmation_required", field: "partial_purchase_confirmed" },
      ],
    });
    expect(decoded?.warnings).toEqual(linkedWarnings);
    expect(decoded?.blockers.map((blocker) => blocker.field)).toEqual([null, "partial_purchase_confirmed"]);
  });

  it("still fails closed for unknown or malformed linked data", () => {
    expect(decodeSubsidyStatusResult({ ...linkedFiling, warnings: ["linked_unknown"] })).toBeNull();
    expect(decodeSubsidyStatusResult({ ...linkedFiling, effects: { ...linkedFiling.effects, filing_snapshot: "maybe" } })).toBeNull();
    expect(decodeSubsidyStatusResult({ ...linkedFiling, linked: { ...linkedFiling.linked, pending_count: -1 } })).toBeNull();
    expect(decodeSubsidyStatusResult({ ...linkedFiling, linked: { ...linkedFiling.linked, next_filing_no: 0 } })).toBeNull();
    expect(decodeSubsidyStatusResult({ ...linkedFiling, blockers: [{ code: "x", field: "receipt_paths" }] })).toBeNull();
  });

  it("has a Japanese message for every warning key", () => {
    for (const warning of SUBSIDY_STATUS_WARNINGS) {
      expect(mapSubsidyStatusWarning(warning)).toMatch(/[ぁ-んァ-ン一-龥]/);
    }
    expect(mapSubsidyStatusWarning("linked_purchases_counted_as_group_expense")).toContain("班の支出");
  });
});

describe("PR6 error keys", () => {
  it("maps each new key only with its SQLSTATE", () => {
    const cases = [
      ["22023", "subsidy_purchase_confirmation_incomplete"],
      ["22023", "subsidy_purchase_partial_confirmation_required"],
      ["42501", "subsidy_item_filing_locked"],
      ["42501", "subsidy_item_linked_content_locked"],
      ["42501", "subsidy_item_linked_delete_locked"],
      ["42501", "subsidy_filing_immutable"],
    ] as const;
    for (const [code, message] of cases) {
      expect(getSubsidyStatusErrorKey({ code, message })).toBe(message);
      expect(getSubsidyStatusErrorKey({ code: "P0001", message })).toBe("unknown");
    }
    expect(mapSubsidyStatusError("subsidy_item_filing_locked")).toBe("支援課へ提出済みの申請内容は変更・削除できません（備考を除く）");
    expect(mapSubsidyStatusError("linked_lifecycle_not_available")).toBe("受領済への変更・受領済からの変更は、支援課からの入金処理の対応後に利用できます");
    expect(subsidyStatusBlockerMessage("subsidy_purchase_partial_confirmation_required")).toBe("一部購入であることを確認してください");
  });

  it("exposes only the item guard keys to the item edit and delete actions", () => {
    expect(getSubsidyItemGuardMessage({ code: "42501", message: "subsidy_item_filing_locked" })).toContain("提出済み");
    expect(getSubsidyItemGuardMessage({ code: "42501", message: "subsidy_item_linked_content_locked" })).toContain("購入が紐付いている");
    expect(getSubsidyItemGuardMessage({ code: "42501", message: "subsidy_item_linked_delete_locked" })).toBe(
      "購入や入金が紐付いている申請は削除できません。実際に支出した購入は「未執行」にしてください。誤って紐付けた購入の場合だけ、購入を削除するか、管理者に紐付けの訂正を依頼してください");
    expect(getSubsidyItemGuardMessage({ code: "P0001", message: "subsidy_item_linked_delete_locked" })).toBeNull();
    expect(getSubsidyItemGuardMessage({ code: "40P01", message: "deadlock detected" })).toBeNull();
    expect(getSubsidyItemGuardMessage({ code: "42501", message: "subsidy_status_permission_denied" })).toBeNull();
    expect(getSubsidyItemGuardMessage(null)).toBeNull();
  });
});

// Spec 4.3, columns P A I R X V C S U D. "." = no UI hard stop (the dry-run
// decides, including evidence), "c" = consult, "f" = forbidden.
const ORDER: SubsidyStatus[] = [
  "pending", "accounting_received", "application_in_progress", "rejected", "application_rejected",
  "approved", "receipt_received", "receipt_submitted", "unexecuted", "paid",
];
const BASE_MATRIX = [
  "...f..cc.c", // P
  "......cc.c", // A (A -> R is allowed)
  "...f..cc.c", // I
  "......cc.c", // R
  "...f..cc.c", // X
  "...f.....c", // V
  "...f.....c", // C
  "cccfc....c", // S (already submitted)
  "...f.....c", // U
  "cccfccccc.", // D (PR7)
];

function expected(row: string, column: number): string {
  return row[column];
}
function code(result: ReturnType<typeof getLinkedSubsidyStatusTargetRestriction>): string {
  return result === null ? "." : result[0];
}
function matrixFor(context: LinkedStatusContext): string[] {
  return ORDER.map((from) => ORDER.map((to) => code(getLinkedSubsidyStatusTargetRestriction(from, to, context))).join(""));
}

describe("linked status hint mirrors the evidence-independent PR6 matrix", () => {
  const none = { filingLocked: false, hasPurchaseLinks: false, hasGrantLinks: false };

  it("matches the base matrix without links, lock or grant", () => {
    expect(matrixFor(none)).toEqual(BASE_MATRIX);
  });

  // Issue #215 narrows Q3 = A: 受付済 (row A) and 申請中 (row I) may return to 受付中
  // with purchase links (warn + reason in SQL); every other source stays consult.
  it("makes a move into 受付中 a consult once purchases are linked, except from 受付済 and 申請中 (#215)", () => {
    const rows = matrixFor({ ...none, hasPurchaseLinks: true });
    rows.forEach((row, index) => {
      const sendBackAllowed = index === 1 || index === 2;
      const expectedRow = index === 0 || sendBackAllowed ? BASE_MATRIX[index] : `c${BASE_MATRIX[index].slice(1)}`;
      expect(row).toBe(expectedRow);
    });
  });

  it("allows the send-back to 受付中 with purchase links only without grant history (#215)", () => {
    const purchaseOnly = { ...none, hasPurchaseLinks: true };
    expect(getLinkedSubsidyStatusTargetRestriction("accounting_received", "pending", purchaseOnly)).toBeNull();
    expect(getLinkedSubsidyStatusTargetRestriction("application_in_progress", "pending", purchaseOnly)).toBeNull();
    const withGrantHistory = { ...purchaseOnly, hasGrantLinks: true };
    expect(getLinkedSubsidyStatusTargetRestriction("accounting_received", "pending", withGrantHistory)).toBe("consult");
    expect(getLinkedSubsidyStatusTargetRestriction("application_in_progress", "pending", withGrantHistory)).toBe("consult");
    for (const from of ["approved", "receipt_received", "unexecuted", "rejected", "application_rejected"] as const) {
      expect(getLinkedSubsidyStatusTargetRestriction(from, "pending", purchaseOnly)).toBe("consult");
    }
  });

  it("keeps a filed item out of the pre-approval states (O2)", () => {
    const rows = matrixFor({ ...none, filingLocked: true });
    rows.forEach((row, fromIndex) => {
      for (let to = 0; to < 5; to += 1) {
        const want = fromIndex === to ? "." : to === 3 && fromIndex !== 1 ? "f" : "c";
        expect(expected(row, to)).toBe(want);
      }
      expect(row.slice(5)).toBe(BASE_MATRIX[fromIndex].slice(5));
    });
  });

  // PR7 spec 6.1 replaces the blanket PR6 O1 grant overlay (intentional change).
  it("treats rejected or deleted grant history like purchase links: only 受付中 becomes a consult (N2)", () => {
    const rows = matrixFor({ ...none, hasGrantLinks: true });
    rows.forEach((row, index) => {
      const expectedRow = index === 0 ? BASE_MATRIX[0] : `c${BASE_MATRIX[index].slice(1)}`;
      expect(row).toBe(expectedRow);
    });
  });

  it("blocks every real change except forbidden ones while a grant awaits confirmation", () => {
    const rows = matrixFor({ ...none, hasGrantLinks: true, hasPendingGrants: true });
    rows.forEach((row, fromIndex) => {
      [...row].forEach((cell, to) => {
        const want = fromIndex === to ? "." : to === 3 && fromIndex !== 1 ? "f" : "c";
        expect(cell).toBe(want);
      });
    });
  });

  it("with received money: never 未執行 or status-only 受領済; 受領済 returns only to V, C or S", () => {
    const rows = matrixFor({ ...none, filingLocked: true, hasGrantLinks: true, hasReceivedGrants: true });
    const columns = ORDER.length;
    rows.forEach((row, fromIndex) => {
      expect(row[ORDER.indexOf("paid")]).toBe(fromIndex === ORDER.indexOf("paid") ? "." : "c");
      expect(row[ORDER.indexOf("unexecuted")]).toBe(fromIndex === ORDER.indexOf("unexecuted") ? "." : "c");
      expect(row).toHaveLength(columns);
    });
    expect(rows[ORDER.indexOf("paid")]).toBe("cccfc...c.");
    expect(rows[ORDER.indexOf("receipt_submitted")]).toBe("cccfc...cc");
  });

  it("a paid item without valid received history stays a consult for every move (spec 6.1)", () => {
    expect(matrixFor({ ...none, filingLocked: true, hasGrantLinks: true })[ORDER.indexOf("paid")]).toBe("cccfccccc.");
  });

  it("dispatches by ledger mode and fails closed without linked context", () => {
    expect(getSubsidyStatusTargetRestriction("approved", "receipt_received", "linked", none)).toBeNull();
    expect(getSubsidyStatusTargetRestriction("approved", "receipt_received", "linked")).toBe("consult");
    expect(getSubsidyStatusTargetRestriction("approved", "receipt_received", "linked", null)).toBe("consult");
    expect(getSubsidyStatusTargetRestriction("receipt_submitted", "paid", "legacy_virtual", none)).toBeNull();
    expect(getSubsidyStatusTargetRestriction("receipt_submitted", "paid", "linked", none)).toBe("consult");
  });
});
