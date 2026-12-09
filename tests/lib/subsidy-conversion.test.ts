import { describe, expect, it } from "vitest";
import { conversionResult, inventorySchema } from "@/lib/subsidy-conversion";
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

  it("displays conversion audit details", () => {
    expect(auditRecordSummary("subsidy_items", null, {
      _rpc: { name: "convert_subsidy_to_linked", reason: "年度内の移行", report_delta: delta,
        attached: [{ transaction_id: id, allocated_amount: 1000 }] },
    }, id)).toContain(`旧方式からの移行 / 支出 -1,000円 / 申請中 0円 / 収入 -2,000円 / 残額 -1,000円 / 経費申請 ${id}（1,000円） / 年度内の移行`);
  });
});
