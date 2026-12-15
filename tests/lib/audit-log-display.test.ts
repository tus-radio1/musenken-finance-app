import { describe, expect, it } from "vitest";
import {
  AUDIT_TABLE_LABELS, auditActorDisplay, auditApprovalChanges, auditChangedFields, auditDateBounds, auditLogParamsSchema,
  auditFieldLabel, auditFieldValueText, auditPageHref, auditRecordSummary, auditValueText, formatAuditTimestamp,
  isBreakGlassAuditLog, isLegacyIntentAuditLog,
} from "@/lib/audit-log-display";
import { formatCurrency } from "@/lib/format";

const actor = "11111111-1111-4111-8111-111111111111";

describe("wallet audit rows", () => {
  const wallet = { id: "w1", name: "金庫", type: "cash", is_active: true, display_order: 10 };

  it("labels the table and accepts it as a filter", () => {
    expect(AUDIT_TABLE_LABELS.financial_accounts).toBe("財布");
    expect(auditLogParamsSchema.parse({ table: "financial_accounts" })).toEqual({ page: 1, table: "financial_accounts" });
  });
  it("summarises an added wallet by name and type", () => {
    expect(auditRecordSummary("financial_accounts", null, wallet, "w1")).toBe("金庫 / 金庫");
    expect(auditRecordSummary("financial_accounts", null, { ...wallet, name: "みずほ", type: "bank" }, "w1"))
      .toBe("みずほ / 銀行口座");
  });
  it("shows a rename with the old and new name", () => {
    expect(auditRecordSummary("financial_accounts", wallet, { ...wallet, name: "現金金庫" }, "w1"))
      .toBe("現金金庫 / 金庫 / 名前の変更: 金庫 → 現金金庫");
  });
  it("shows a deactivation as 停止 and a reactivation as 再開", () => {
    expect(auditRecordSummary("financial_accounts", wallet, { ...wallet, is_active: false }, "w1"))
      .toBe("金庫 / 金庫 / 停止");
    expect(auditRecordSummary("financial_accounts", { ...wallet, is_active: false }, wallet, "w1"))
      .toBe("金庫 / 金庫 / 再開");
  });
  it("summarises a deleted wallet from its old data and falls back to the record id", () => {
    expect(auditRecordSummary("financial_accounts", wallet, null, "w1")).toBe("金庫 / 金庫");
    expect(auditRecordSummary("financial_accounts", null, null, "w1")).toBe("w1");
  });
  it("labels the changed columns in Japanese and shows state and type as words", () => {
    expect(auditFieldLabel("financial_accounts", "is_active")).toBe("状態（is_active）");
    expect(auditFieldLabel("financial_accounts", "name")).toBe("名前（name）");
    expect(auditFieldLabel("financial_accounts", "type")).toBe("種別（type）");
    expect(auditFieldLabel("financial_accounts", "display_order")).toBe("並び順（display_order）");
    expect(auditFieldLabel("financial_accounts", "updated_at")).toBe("updated_at");
    expect(auditFieldLabel("transactions", "is_active")).toBe("is_active");
    expect(auditFieldValueText("financial_accounts", "is_active", false)).toBe("停止中");
    expect(auditFieldValueText("financial_accounts", "is_active", true)).toBe("有効");
    expect(auditFieldValueText("financial_accounts", "type", "bank")).toBe("銀行口座");
    expect(auditFieldValueText("financial_accounts", "display_order", 30)).toBe("30");
    expect(auditFieldValueText("transactions", "is_active", true)).toBe("true");
  });
});

describe("cash count audit rows", () => {
  it("labels the table and accepts it as a filter", () => {
    expect(AUDIT_TABLE_LABELS.cash_counts).toBe("金庫の枚数");
    expect(auditLogParamsSchema.parse({ table: "cash_counts" })).toEqual({ page: 1, table: "cash_counts" });
  });
  it("summarises a row by its count date and JPY total, ignoring foreign currency", () => {
    const row = {
      counted_on: "2026-12-14", yen_10000: 2, yen_1000: 3, yen_5: 4,
      foreign_items: [{ currency: "USD", denomination: 100, quantity: 9 }],
    };
    expect(auditRecordSummary("cash_counts", null, row, "id-1")).toBe(`2026-12-14 / 日本円 ${formatCurrency(23_020)}`);
  });
  it("summarises a deleted row from its old data", () => {
    expect(auditRecordSummary("cash_counts", { counted_on: "2026-12-01", yen_500: 1 }, null, "id-1"))
      .toBe(`2026-12-01 / 日本円 ${formatCurrency(500)}`);
  });
});

describe("audit search params", () => {
  it("defaults to the first page and accepts blank filter controls", () => {
    expect(auditLogParamsSchema.parse({ table: "", action: "", actor: "", from: "", to: "" })).toEqual({ page: 1 });
  });
  it.each([
    { page: "0" }, { page: "-1" }, { page: "1.5" }, { page: "NaN" }, { page: "1000001" },
    { table: "unknown" }, { action: "EXECUTE" }, { actor: "invalid" },
    { from: "2026-02-30" }, { to: "yesterday" },
    { from: "2026-10-26", to: "2026-10-25" }, { table: ["profiles", "transactions"] },
  ])("rejects invalid params %j", (params) => {
    expect(auditLogParamsSchema.safeParse(params).success).toBe(false);
  });
  it("labels subsidy links and accepts them as a table filter", () => {
    expect(AUDIT_TABLE_LABELS.subsidy_item_links).toBe("支援金の紐づけ");
    expect(auditLogParamsSchema.parse({ table: "subsidy_item_links" })).toEqual({
      page: 1, table: "subsidy_item_links",
    });
  });
  it("retains every filter while changing pages", () => {
    const params = auditLogParamsSchema.parse({ page: "2", table: "transactions", action: "INSERT", actor, from: "2026-10-25", to: "2026-10-25" });
    const url = new URL(auditPageHref(params, 3), "http://localhost");
    expect(Object.fromEntries(url.searchParams)).toEqual({ ...params, page: "3" });
  });
  it("accepts flag=break_glass and treats an empty flag as unset", () => {
    expect(auditLogParamsSchema.parse({ flag: "break_glass" })).toEqual({ page: 1, flag: "break_glass" });
    expect(auditLogParamsSchema.parse({ flag: "" })).toEqual({ page: 1 });
  });
  it("rejects an unknown flag value", () => {
    expect(auditLogParamsSchema.safeParse({ flag: "x" }).success).toBe(false);
  });
  it("keeps the flag filter when paging", () => {
    const params = auditLogParamsSchema.parse({ flag: "break_glass" });
    const url = new URL(auditPageHref(params, 2), "http://localhost");
    expect(Object.fromEntries(url.searchParams)).toEqual({ flag: "break_glass", page: "2" });
  });
  it("includes the entire end date in JST", () => {
    expect(auditDateBounds({ from: "2026-10-25", to: "2026-10-25" })).toEqual({ from: "2026-10-24T15:00:00.000Z", until: "2026-10-25T15:00:00.000Z" });
    expect(auditDateBounds({})).toEqual({ from: undefined, until: undefined });
  });
});

describe("audit diffs", () => {
  it("shows only changed, inserted and removed keys", () => {
    expect(auditChangedFields({ same: 1, amount: 100, removed: true }, { same: 1, amount: 200, added: null })).toEqual([
      { key: "added", before: undefined, after: null },
      { key: "amount", before: 100, after: 200 },
      { key: "removed", before: true, after: undefined },
    ]);
  });
  it("compares nested values independently of JSON object key order", () => {
    expect(auditChangedFields({ nested: { a: 1, b: [2, 3] } }, { nested: { b: [2, 3], a: 1 } })).toEqual([]);
    expect(auditChangedFields({ array: [1, 2] }, { array: [2, 1] })).toHaveLength(1);
  });
  it("handles insert, delete, absent data and unchanged values", () => {
    expect(auditChangedFields(null, { name: "New" })).toEqual([{ key: "name", before: undefined, after: "New" }]);
    expect(auditChangedFields({ name: "Old" }, null)).toEqual([{ key: "name", before: "Old", after: undefined }]);
    expect(auditChangedFields(null, null)).toEqual([]);
  });
  it("keeps text literal and distinguishes missing values from null", () => {
    expect(auditValueText("<script>alert(1)</script>")).toBe("<script>alert(1)</script>");
    expect(auditValueText(undefined)).toBe("（なし）");
    expect(auditValueText(null)).toBe("null");
    expect(auditValueText({ nested: [false, 0] })).toBe('{"nested":[false,0]}');
  });
  it("does not duplicate private RPC metadata in the visible field diff", () => {
    expect(auditChangedFields(
      { status: "pending" },
      { status: "approved", _rpc: { name: "set_subsidy_status", reason: "確認済み" } },
    )).toEqual([{ key: "status", before: "pending", after: "approved" }]);
  });
});

describe("audit summaries", () => {
  it("labels system actors and preserves service, user and legacy fallbacks", () => {
    expect(auditActorDisplay("system", "update-fiscal-year")).toBe("システム (update-fiscal-year)");
    expect(auditActorDisplay("system", null)).toBe("システム (不明)");
    expect(auditActorDisplay("service", null)).toBe("サービス");
    expect(auditActorDisplay("user", null, "Deleted actor")).toBe("Deleted actor");
    expect(auditActorDisplay("unknown", null)).toBe("不明");
  });
  it("uses the new transaction values and falls back to old values on delete", () => {
    const old = { date: "2026-10-25", description: "移動", amount: -500 };
    expect(auditRecordSummary("transactions", old, { amount: 700 }, "id")).toBe("2026-10-25 / 移動 / ￥700");
    expect(auditRecordSummary("transactions", old, null, "id")).toContain("移動");
  });
  it("uses names for members and subsidies, with record ID as fallback", () => {
    expect(auditRecordSummary("profiles", null, { name: "部員", student_number: "1234567" }, "id")).toBe("部員");
    expect(auditRecordSummary("subsidy_items", { name: "支援金" }, null, "id")).toBe("支援金");
    expect(auditRecordSummary("transactions", null, null, "id")).toBe("id");
  });
  it("shows subsidy status RPC transitions with reason and class", () => {
    expect(auditRecordSummary("subsidy_items", { status: "approved" }, {
      name: "合宿費", status: "unexecuted",
      _rpc: { name: "set_subsidy_status", transition_class: "warn", reason: "領収書が間に合わない", warning_keys: [] },
    }, "id")).toBe("合宿費 / 審査通過 → 未執行 / 確認付き / 理由: 領収書が間に合わない");
  });
  it("summarizes the exact password reset request marker with its target ID", () => {
    const targetId = "22222222-2222-4222-8222-222222222222";
    expect(auditRecordSummary("profiles", null, {
      event: "password_reset_requested",
      target_user_id: targetId,
    }, targetId)).toBe(`パスワードリセット要求 / ${targetId}`);
    expect(auditRecordSummary("profiles", null, { name: "部員" }, targetId)).toBe("部員");
  });
  it("uses the existing fallback for malformed or unrelated request markers", () => {
    const targetId = "22222222-2222-4222-8222-222222222222";
    expect(auditRecordSummary("profiles", null, {
      event: "password_reset_requested",
      target_user_id: "different-target",
    }, targetId)).toBe(targetId);
    expect(auditRecordSummary("profiles", null, {
      event: "other-event",
      target_user_id: targetId,
      name: "部員",
    }, targetId)).toBe("部員");
    expect(auditRecordSummary("transactions", null, {
      event: "password_reset_requested",
      target_user_id: targetId,
    }, targetId)).toBe(targetId);
  });
  it("keeps generic display support for historical profile fields", () => {
    expect(auditChangedFields({ student_number: "1234567" }, { student_number: "7654321" })).toEqual([
      { key: "student_number", before: "1234567", after: "7654321" },
    ]);
  });
  it("formats a UTC timestamp in JST across the date boundary", () => {
    expect(formatAuditTimestamp("2026-10-24T15:00:00Z")).toBe("2026/10/25 00:00:00");
  });
});

describe("break-glass review helpers", () => {
  it("isBreakGlassAuditLog returns true only for the admin_self_row_correction marker", () => {
    expect(isBreakGlassAuditLog({ break_glass: "admin_self_row_correction" })).toBe(true);
    expect(isBreakGlassAuditLog({ break_glass: "other" })).toBe(false);
    expect(isBreakGlassAuditLog({ description: "x" })).toBe(false);
    expect(isBreakGlassAuditLog(null)).toBe(false);
    expect(isBreakGlassAuditLog(["admin_self_row_correction"])).toBe(false);
  });
  it("isLegacyIntentAuditLog detects phase intent", () => {
    expect(isLegacyIntentAuditLog({ phase: "intent" })).toBe(true);
    expect(isLegacyIntentAuditLog({ phase: "result" })).toBe(false);
    expect(isLegacyIntentAuditLog(null)).toBe(false);
  });
  it("auditApprovalChanges returns only changed approval fields in fixed order", () => {
    const before = { approved_by: null, rejected_reason: null, description: "a", approval_status: "pending", created_by: "u1", approved_at: null };
    const after = { approved_by: "u2", rejected_reason: null, description: "b", approval_status: "approved", created_by: "u2", approved_at: "2026-12-14T00:00:00Z" };
    expect(auditApprovalChanges(before, after).map((change) => change.key)).toEqual([
      "created_by", "approval_status", "approved_by", "approved_at",
    ]);
    expect(auditApprovalChanges({ description: "a" }, { description: "b" })).toEqual([]);
    expect(auditApprovalChanges(null, null)).toEqual([]);
  });
});
