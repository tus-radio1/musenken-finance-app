import { describe, expect, it } from "vitest";
import { conversionErrorMessage, conversionResult, conversionWarningMessage, inventorySchema } from "@/lib/subsidy-conversion";
import { auditRecordSummary } from "@/lib/audit-log-display";

const id = "11111111-1111-4111-8111-111111111111";
const delta = { fiscal_year_id: 2026, accounting_group_id: id, expenses: -1000, pending: 0, income: -2000, remaining: -1000 };
const preview = {
  schema_version: 1, operation: "convert_subsidy_to_linked", dry_run: true, applied: false, noop: false,
  operation_id: null, conversion_id: null, classification: { class: "convertible", reason: "approved_with_candidate" },
  item: { id, status: "approved", version: 1, ledger_mode: "legacy_virtual", projected_ledger_mode: "linked",
    requested_amount: 3000, approved_amount: 2000, actual_amount: 1000, has_item_receipt: false },
  legacy_virtual: { virtual_expense: 1000, virtual_income: 2000 },
  transactions: [], report_delta: delta, wallet_balances_unchanged: true,
  warnings: ["conversion_irreversible"], blockers: [], can_execute: true, reason_required: true, self_involved: false,
};

describe("subsidy conversion payloads", () => {
  it("rejects unknown schema versions, warning codes and unsafe amounts", () => {
    expect(conversionResult.safeParse(preview).success).toBe(true);
    expect(conversionResult.safeParse({ ...preview, schema_version: 2 }).success).toBe(false);
    expect(conversionResult.safeParse({ ...preview, warnings: ["future_warning"] }).success).toBe(false);
    expect(conversionResult.safeParse({ ...preview, report_delta: { ...delta, pending: 2 ** 53 } }).success).toBe(false);
    expect(conversionResult.safeParse({ ...preview, report_delta: { ...delta, expenses: "-1000" } }).success).toBe(false);
  });

  it("accepts deleted inventory entries with their reduced payload", () => {
    expect(inventorySchema.safeParse({
      schema_version: 1, fiscal_year_id: 2026, flag_enabled: false, summary: [],
      items: [{ id, class: "not_convertible", reason: "soft_deleted", deleted: true }],
    }).success).toBe(true);
  });

  it("requires a non-null accounting group in the item and delta contracts", () => {
    expect(conversionResult.safeParse({ ...preview, report_delta: { ...delta, accounting_group_id: null } }).success).toBe(false);
    expect(inventorySchema.safeParse({
      schema_version: 1, fiscal_year_id: 2026, flag_enabled: false,
      summary: [{ class: "convertible", reason: "approved_no_purchase", items: 1 }],
      items: [{
        id, class: "convertible", reason: "approved_no_purchase", deleted: false,
        name: "品目", status: "approved", version: 1, accounting_group_id: null, applicant_id: null,
        requested_amount: 1, approved_amount: 1, actual_amount: 0, has_item_receipt: false,
        possible_double_count: false, report_delta: { expenses: 0, pending: 0, income: 0, remaining: 0 }, candidates: [],
      }],
    }).success).toBe(false);
  });

  it("maps every §8 error key to a specific UI message", () => {
    const errors: [string, string][] = [
      ["subsidy_auth_required", "42501"], ["subsidy_password_change_required", "42501"],
      ["subsidy_purchase_permission_denied", "42501"], ["subsidy_conversion_permission_denied", "42501"],
      ["subsidy_linked_feature_disabled", "42501"], ["subsidy_group_filing_denied", "42501"],
      ["subsidy_past_year_denied", "42501"], ["subsidy_item_not_found", "P0002"],
      ["subsidy_purchase_not_found", "P0002"], ["subsidy_conversion_conflict", "55000"],
      ["subsidy_conversion_preview_stale", "55000"], ["subsidy_conversion_already_linked", "42501"],
      ["subsidy_conversion_not_current_year", "42501"], ["subsidy_conversion_inconsistent_state", "42501"],
      ["subsidy_conversion_legacy_fk_present", "42501"], ["subsidy_conversion_status_not_convertible", "42501"],
      ["subsidy_conversion_move_back_required", "42501"], ["subsidy_conversion_approved_amount_required", "42501"],
      ["subsidy_conversion_purchase_required", "42501"], ["subsidy_conversion_purchase_not_allowed", "22023"],
      ["subsidy_purchase_fiscal_year_invalid", "22023"], ["subsidy_conversion_immutable", "42501"],
      ["subsidy_invalid_input", "22023"], ["subsidy_reason_required", "22023"],
      ["subsidy_receipt_required", "22023"], ["subsidy_purchase_state_invalid", "22023"],
      ["subsidy_purchase_allocation_exceeded", "22023"], ["subsidy_transition_consult_required", "42501"],
      ["subsidy_purchase_locked", "42501"],
    ];
    for (const [key, sqlstate] of errors) {
      expect(conversionErrorMessage(key, sqlstate), key).toBeTruthy();
      expect(conversionErrorMessage(key, sqlstate), key).not.toBe("移行の結果を確認できませんでした。再読み込みしてください");
    }
    expect(conversionErrorMessage("subsidy_purchase_permission_denied")).toBe(conversionErrorMessage("subsidy_conversion_permission_denied"));
    expect(conversionErrorMessage("subsidy_conversion_conflict")).toBe("申請または経費申請が更新されています。再読み込みして確認し直してください");
    expect(conversionErrorMessage("subsidy_conversion_preview_stale")).toBe("確認した時点から集計への影響が変わりました。もう一度確認してください");
    expect(conversionErrorMessage("subsidy_conversion_purchase_not_allowed")).toBe("審査通過前の申請には経費申請を紐付けられません");
  });

  it("pins every §7.9 conversion warning to its exact Japanese text", () => {
    const withPurchase = conversionResult.parse({
      ...preview,
      transactions: [{ transaction_id: id, version: 1, version_after: null, approval_status: "pending", amount: 15000, existing_allocated_total: 0, allocated_amount: 12000 }],
    });
    expect(conversionWarningMessage("conversion_removes_virtual_income", withPurchase)).toBe("算定額 ¥2,000 は収入から外れます。支援課からの入金を登録・確認した時点で収入に計上されます。");
    expect(conversionWarningMessage("conversion_removes_virtual_expense", withPurchase)).toBe("旧方式の支出行（¥1,000）は出納帳・予算の集計から外れます。");
    expect(conversionWarningMessage("conversion_resolves_double_count", withPurchase)).toBe("紐付ける経費申請との二重計上が解消されます。");
    expect(conversionWarningMessage("conversion_purchase_differs_from_actual", withPurchase)).toBe("紐付ける金額の合計（¥12,000）が実経費額（¥1,000）と異なります。");
    expect(conversionWarningMessage("conversion_attaches_confirmed_purchase", withPurchase)).toBe("承認済みの経費申請は承認状態のまま紐付けます。");
    expect(conversionWarningMessage("conversion_attaches_refunded_purchase", withPurchase)).toBe("返金済みの経費申請を紐付けます。紐付け後は内訳を変更できません。");
    expect(conversionWarningMessage("conversion_legacy_receipt_retained", withPurchase)).toBe("品目に登録済みの領収書は参照用に残ります。今後の領収書は経費申請に登録してください。");
    expect(conversionWarningMessage("conversion_self_involved", withPurchase)).toBe("自分の申請または経費申請が含まれます。");
    expect(conversionWarningMessage("conversion_irreversible", withPurchase)).toBe("移行は取り消せません。");
  });

  it("displays conversion audit details", () => {
    expect(auditRecordSummary("subsidy_items", null, {
      _rpc: { name: "convert_subsidy_to_linked", reason: "年度内の移行", report_delta: delta,
        attached: [{ transaction_id: id, allocated_amount: 1000 }] },
    }, id)).toContain(`旧方式からの移行 / 支出 -1,000円 / 申請中 0円 / 収入 -2,000円 / 残額 -1,000円 / 経費申請 ${id}（1,000円） / 年度内の移行`);
  });
});
