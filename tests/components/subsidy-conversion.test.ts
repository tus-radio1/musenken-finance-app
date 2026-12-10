import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { inventorySchema, conversionResult } from "@/lib/subsidy-conversion";
import {
  canExecuteConversion,
  conversionBlockerText,
  conversionFailureNeedsReload,
  conversionAttachmentRequirement,
  conversionPreviewReducer,
  initialConversionPreviewState,
  startConversionFlight,
  visibleConversionBlockers,
} from "@/lib/subsidy-conversion-ui";

vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("@/app/(authenticated)/subsidies/conversion-actions", () => ({
  executeSubsidyConversion: vi.fn(), previewSubsidyConversion: vi.fn(), searchConversionPurchases: vi.fn(),
}));

const ID = "11111111-1111-4111-8111-111111111111";
const GROUP = "22222222-2222-4222-8222-222222222222";
const baseInventory = {
  schema_version: 1,
  fiscal_year_id: 2026,
  flag_enabled: true,
  summary: [{ class: "convertible", reason: "approved_no_purchase", items: 1 }],
  items: [{
    id: ID, class: "convertible", reason: "approved_no_purchase", deleted: false,
    name: "測定器", status: "approved", version: 1, accounting_group_id: GROUP, applicant_id: ID,
    requested_amount: 3000, approved_amount: 2000, actual_amount: 0, has_item_receipt: false,
    possible_double_count: false,
    report_delta: { expenses: 0, pending: 0, income: -2000, remaining: -2000 }, candidates: [],
  }],
};
describe("conversion preview state", () => {
  it.each(["allocation", "reason", "search"] as const)("invalidates a preview after a %s change", (reason) => {
    const validResult = conversionResult.parse({
      schema_version: 1, operation: "convert_subsidy_to_linked", dry_run: true, applied: false, noop: false,
      operation_id: null, conversion_id: null, classification: { class: "convertible", reason: "approved_no_purchase" },
      item: { id: ID, status: "approved", version: 1, ledger_mode: "legacy_virtual", projected_ledger_mode: "linked", requested_amount: 3000, approved_amount: 2000, actual_amount: 0, has_item_receipt: false },
      legacy_virtual: { virtual_expense: 0, virtual_income: 2000 }, transactions: [],
      report_delta: { fiscal_year_id: 2026, accounting_group_id: GROUP, expenses: 0, pending: 0, income: -2000, remaining: -2000 },
      wallet_balances_unchanged: true, warnings: ["conversion_irreversible"], blockers: [], can_execute: true, reason_required: true, self_involved: false,
    });
    const state = { preview: { data: validResult, input: { id: ID, status: "approved" as const, version: 1, transactions: [], reason: "移行" } }, acknowledged: true };
    expect(conversionPreviewReducer(state, { type: "invalidate", reason })).toEqual(initialConversionPreviewState);
  });

  it("enables execution only with a fresh executable preview, acknowledgement, reason and flag", () => {
    const ready = { flag: true, acknowledged: true, canExecute: true, reason: "移行", busy: false, searching: false, needsReload: false };
    expect(canExecuteConversion(ready)).toBe(true);
    expect(canExecuteConversion({ ...ready, flag: false })).toBe(false);
    expect(canExecuteConversion({ ...ready, canExecute: false })).toBe(false);
    expect(canExecuteConversion({ ...ready, acknowledged: false })).toBe(false);
    expect(canExecuteConversion({ ...ready, reason: " " })).toBe(false);
  });

  it("requires reload after stale execution and guards against duplicate submissions", () => {
    expect(conversionFailureNeedsReload(true, "確認した時点から集計への影響が変わりました。もう一度確認してください")).toBe(true);
    expect(conversionFailureNeedsReload(false, "申請または経費申請が更新されています。再読み込みして確認し直してください")).toBe(true);
    expect(conversionFailureNeedsReload(false, "入力内容を確認してください")).toBe(false);
    const guard = { current: false };
    expect(startConversionFlight(guard)).toBe(true);
    expect(startConversionFlight(guard)).toBe(false);
    guard.current = false;
    expect(startConversionFlight(guard)).toBe(true);
  });

  it("ties transaction blockers to candidate descriptions and removes the duplicate flag blocker", () => {
    const blockers = [
      { code: "subsidy_linked_feature_disabled", transaction_id: null },
      { code: "subsidy_purchase_state_invalid", transaction_id: ID },
    ];
    expect(visibleConversionBlockers(blockers, false)).toEqual([blockers[1]]);
    expect(visibleConversionBlockers(blockers, true)).toEqual(blockers);
    expect(conversionBlockerText({
      message: "経費申請の状態を確認してください",
      transactionId: ID,
      candidates: [{ transaction_id: ID, date: "2026-12-09", description: "備品購入" }],
    })).toBe("2026-12-09 備品購入: 経費申請の状態を確認してください");
  });

  it("shows the attachment section only where purchases are permitted and marks every required case", () => {
    for (const status of ["pending", "accounting_received", "application_in_progress"]) {
      expect(conversionAttachmentRequirement(status, 100, true)).toEqual({ visible: false, required: false });
    }
    expect(conversionAttachmentRequirement("unexecuted", 0, false)).toEqual({ visible: true, required: true });
    expect(conversionAttachmentRequirement("approved", 100, false)).toEqual({ visible: true, required: true });
    expect(conversionAttachmentRequirement("approved", 0, true)).toEqual({ visible: true, required: true });
    expect(conversionAttachmentRequirement("approved", 0, false)).toEqual({ visible: true, required: false });
  });

  it("renders attachment headings and the migration-required note by status", async () => {
    const { ConversionPurchaseSectionHeader } = await import("@/components/subsidy/conversion-preview-dialog");
    const heading = (status: string, actualAmount: number | null, hasItemReceipt: boolean) => renderToStaticMarkup(
      createElement(ConversionPurchaseSectionHeader, { status, actualAmount, hasItemReceipt }),
    );
    for (const status of ["pending", "accounting_received", "application_in_progress"]) {
      expect(heading(status, 100, true)).toBe("");
    }
    expect(heading("unexecuted", 0, false)).toContain("紐付ける経費申請（移行に必須）");
    expect(heading("approved", 100, false)).toContain("紐付ける経費申請（移行に必須）");
    expect(heading("approved", 0, true)).toContain("紐付ける経費申請（移行に必須）");
    expect(heading("approved", 0, false)).toContain("紐付ける経費申請");
    expect(heading("approved", 0, false)).not.toContain("移行に必須");
  });
});

describe("conversion inventory and manager dialog", () => {
  it("renders inventory read failures as an error state", async () => {
    const { ConversionInventoryState } = await import("@/app/(authenticated)/subsidies/manage/conversion/client-page");
    const html = renderToStaticMarkup(createElement(ConversionInventoryState, { inventory: null, profiles: {}, groups: {} }));
    expect(html).toContain("移行対象を取得できませんでした");
    expect(html).not.toContain("対象の申請はありません");
  });

  it("shows the deleted-only note separately and counts only visible rows under their class", async () => {
    const { ConversionInventory } = await import("@/app/(authenticated)/subsidies/manage/conversion/client-page");
    const inventory = inventorySchema.parse({
      ...baseInventory,
      summary: [{ class: "not_convertible", reason: "soft_deleted", items: 2 }],
      items: [
        { ...baseInventory.items[0], class: "not_convertible", reason: "receipt_without_actual" },
        { id: "33333333-3333-4333-8333-333333333333", class: "not_convertible", reason: "soft_deleted", deleted: true },
      ],
    });
    const html = renderToStaticMarkup(createElement(ConversionInventory, { inventory, profiles: {}, groups: {} }));
    expect(html).toContain("削除済みは管理者のみ表示");
    expect(html).toContain("削除済み（1件・管理者のみ）");
    expect(html).toContain("移行対象外（1件）");
    expect(html).toContain("領収書に対応する経費申請を確認してください");
  });

  it("hides linked legacy fields but keeps the legacy edit form unchanged", async () => {
    const { manageEditFieldVisibility } = await import("@/app/(authenticated)/subsidies/manage/_components/manage-edit-visibility");
    expect(manageEditFieldVisibility(true)).toEqual({
      showReceiptDate: false, showActualAmount: false, showReceiptUpload: false, calculatedAmountReadOnly: true,
    });
    expect(manageEditFieldVisibility(false)).toEqual({
      showReceiptDate: true, showActualAmount: true, showReceiptUpload: true, calculatedAmountReadOnly: false,
    });
  });

  it("omits legacy financial fields from linked-item updates and preserves them for legacy items", async () => {
    const { legacyEditFields } = await import("@/app/(authenticated)/subsidies/manage/_components/manage-edit-payload");
    const fields = { approved_amount: 2000, actual_amount: 1000, receipt_date: "2026-02-01", receipt_url: "receipt.pdf" };
    expect(legacyEditFields(true, fields)).toEqual({});
    expect(legacyEditFields(false, fields)).toEqual(fields);
  });
});
