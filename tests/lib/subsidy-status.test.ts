import { describe, expect, it } from "vitest";
import {
  decodeSubsidyStatusResult,
  getSubsidyItemGuardMessage,
  getSubsidyStatusErrorKey,
  getSubsidyStatusTargetRestriction,
  mapSubsidyStatusError,
  mapSubsidyStatusWarning,
  subsidyStatusBlockerMessage,
  type SubsidyStatusResult,
} from "@/lib/subsidy-status";

const ID = "33333333-3333-4333-8333-333333333333";
const baseResult: SubsidyStatusResult = {
  schema_version: 1,
  id: ID,
  ledger_mode: "legacy_virtual",
  from: "accounting_received",
  to: "application_in_progress",
  version: 7,
  result_version: 8,
  class: "allow",
  can_execute: true,
  dry_run: true,
  applied: false,
  idempotent: false,
  reason_required: false,
  effective_approved_amount: null,
  effects: {
    transactions: "unchanged",
    amount_fields: "preserved",
    receipt_fields: "preserved",
    filing_locked_before: false,
    filing_locked_after: false,
    legacy_ledger_may_change: true,
  },
  warnings: ["legacy_ledger_recalculated", "transactions_preserved"],
  blockers: [],
};

describe("subsidy status RPC response", () => {
  it("decodes complete results and fails closed for malformed or unknown data", () => {
    expect(decodeSubsidyStatusResult(baseResult)).toEqual(baseResult);
    expect(decodeSubsidyStatusResult({ ...baseResult, version: 0 })).toBeNull();
    expect(decodeSubsidyStatusResult({ ...baseResult, warnings: ["unknown_warning"] })).toBeNull();
    expect(decodeSubsidyStatusResult(null)).toBeNull();
  });

  it("retains a valid zero approved amount and blocker fields", () => {
    const result = decodeSubsidyStatusResult({
      ...baseResult,
      to: "approved",
      effective_approved_amount: 0,
      can_execute: false,
      blockers: [{ code: "subsidy_reason_required", field: "reason" }],
    });
    expect(result?.effective_approved_amount).toBe(0);
    expect(result?.blockers).toEqual([{ code: "subsidy_reason_required", field: "reason" }]);
  });
});

describe("subsidy status error and warning mapping", () => {
  it("maps only matching SQLSTATE and stable message keys", () => {
    expect(getSubsidyStatusErrorKey({ code: "42501", message: "subsidy_status_permission_denied" })).toBe("subsidy_status_permission_denied");
    expect(getSubsidyStatusErrorKey({ code: "42501", message: "not a stable key" })).toBe("unknown");
    expect(getSubsidyStatusErrorKey({ code: "55000", message: "subsidy_status_conflict" })).toBe("subsidy_status_conflict");
    expect(getSubsidyStatusErrorKey({ code: "40P01", message: "deadlock" })).toBe("concurrency");
    expect(mapSubsidyStatusError("linked_lifecycle_not_available")).toContain("支援課からの入金処理");
    expect(mapSubsidyStatusError("unknown")).toBe("ステータスの更新に失敗しました");
    expect(mapSubsidyStatusWarning("transactions_preserved")).toContain("変更・削除されず");
    expect(subsidyStatusBlockerMessage("subsidy_reason_required")).toBe("変更理由を入力してください");
    expect(subsidyStatusBlockerMessage("unknown_blocker")).toContain("入力内容を確認");
    expect(getSubsidyItemGuardMessage({ message: "subsidy_items: linked item must be changed through its RPC" }))
      .toBe("新しい管理方式の申請は、この項目を直接変更できません");
  });
});

describe("status dropdown hard stops", () => {
  it("keeps the PR2 D and linked boundaries visible without duplicating other classification", () => {
    expect(getSubsidyStatusTargetRestriction("receipt_submitted", "paid", "legacy_virtual")).toBeNull();
    expect(getSubsidyStatusTargetRestriction("approved", "paid", "legacy_virtual")).toBe("consult");
    expect(getSubsidyStatusTargetRestriction("paid", "approved", "legacy_virtual")).toBe("consult");
    expect(getSubsidyStatusTargetRestriction("application_in_progress", "rejected", "legacy_virtual")).toBe("forbidden");
    expect(getSubsidyStatusTargetRestriction("pending", "accounting_received", "linked")).toBe("consult");
    expect(getSubsidyStatusTargetRestriction("pending", "pending", "linked")).toBeNull();
    expect(getSubsidyStatusTargetRestriction("pending", "accounting_received", "legacy_virtual")).toBeNull();
  });
});
