import { describe, expect, it } from "vitest";
import {
  decodeSubsidyStatusResult,
  getSubsidyItemGuardMessage,
  getSubsidyStatusErrorKey,
  getSubsidyStatusTargetRestriction,
  LINKED_CONTENT_LOCKED_MESSAGE,
  linkedStatusChangeNote,
  mapSubsidyStatusError,
  mapSubsidyStatusWarning,
  previewLinkedStatusChangeNote,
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

describe("issue #215 wording", () => {
  it("maps the linked-content lock to a message that keeps 申請額 editable before the review", () => {
    const error = { code: "42501", message: "subsidy_item_linked_content_locked" };
    expect(mapSubsidyStatusError(getSubsidyStatusErrorKey(error))).toBe(LINKED_CONTENT_LOCKED_MESSAGE);
    expect(getSubsidyItemGuardMessage(error)).toBe(LINKED_CONTENT_LOCKED_MESSAGE);
    expect(LINKED_CONTENT_LOCKED_MESSAGE).toBe("購入が紐付いている申請は、会計グループ・申請者・年度を変更できません。申請額は審査通過前のみ変更できます");
  });

  it.each(["accounting_received", "application_in_progress"] as const)("explains the send-back of a linked %s item to 受付中", (from) => {
    expect(linkedStatusChangeNote(from, "pending", 1)).toBe("紐付いた購入はそのまま残ります。受付中の間、申請者は申請額などを編集できます（会計グループは変更できません）");
    expect(linkedStatusChangeNote(from, "pending", 0)).toBeNull();
  });

  it.each([["accounting_received", "rejected"], ["application_in_progress", "application_rejected"]] as const)("explains that purchases stay as 部費 when %s becomes %s", (from, to) => {
    expect(linkedStatusChangeNote(from, to, 2)).toBe("紐付いた購入は残り、部費の負担になります");
    expect(linkedStatusChangeNote(from, to, 0)).toBeNull();
  });

  describe("previewLinkedStatusChangeNote", () => {
    const linked = { purchase_link_count: 1 } as NonNullable<SubsidyStatusResult["linked"]>;
    const preview = (overrides: Partial<SubsidyStatusResult>): SubsidyStatusResult => ({ ...baseResult, linked, ...overrides });

    it("shows the send-back note on an executable preview", () => {
      expect(previewLinkedStatusChangeNote("accounting_received", "pending", preview({ can_execute: true })))
        .toBe(linkedStatusChangeNote("accounting_received", "pending", 1));
    });

    it("hides the note on a blocked preview so it cannot contradict the blockers", () => {
      expect(previewLinkedStatusChangeNote("accounting_received", "pending", preview({ can_execute: false, class: "consult" }))).toBeNull();
    });

    it("has no note before a preview exists or without linked evidence", () => {
      expect(previewLinkedStatusChangeNote("accounting_received", "pending", null)).toBeNull();
      expect(previewLinkedStatusChangeNote("accounting_received", "pending", preview({ linked: undefined }))).toBeNull();
    });
  });

  it("has no note for other changes", () => {
    expect(linkedStatusChangeNote("pending", "accounting_received", 1)).toBeNull();
    expect(linkedStatusChangeNote("approved", "pending", 1)).toBeNull();
  });

  it("offers the send-back 受付済/申請中 → 受付中 as a selectable target for a linked item with purchases", () => {
    const context = { filingLocked: false, hasPurchaseLinks: true, hasGrantLinks: false };
    expect(getSubsidyStatusTargetRestriction("accounting_received", "pending", "linked", context)).toBeNull();
    expect(getSubsidyStatusTargetRestriction("application_in_progress", "pending", "linked", context)).toBeNull();
    expect(getSubsidyStatusTargetRestriction("approved", "pending", "linked", context)).toBe("consult");
    expect(getSubsidyStatusTargetRestriction("accounting_received", "pending", "linked", { ...context, hasGrantLinks: true })).toBe("consult");
  });
});
