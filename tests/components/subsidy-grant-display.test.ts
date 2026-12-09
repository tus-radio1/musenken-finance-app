import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { auditRecordSummary } from "@/lib/audit-log-display";
import { formatCurrency } from "@/lib/format";
import { getTransactionRowPermissions } from "@/lib/roles/permissions";
import { buildRoleAccess } from "@/lib/roles/parse";
import type { GrantHistoryEntry, ItemGrantSummary } from "@/lib/subsidy-grant";
import type { SubsidyLinkedEvidence } from "@/lib/subsidy-status";

vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));

const { GrantHistory } = await import("@/components/subsidy/grant-history");
const { LinkedStatusPreview } = await import("@/app/(authenticated)/subsidies/manage/_components/linked-status-preview");

const TX = "11111111-1111-4111-8111-111111111111";
const ITEM = "22222222-2222-4222-8222-222222222222";

const pendingEntry: GrantHistoryEntry = {
  transactionId: TX, version: 1, date: "2026-12-08", amount: 6000, description: "支援課入金", remarks: null,
  approvalStatus: "pending", state: "pending", rejectedReason: null, accountingGroupId: null, walletId: null,
  walletName: "銀行口座", walletActive: true, createdByName: "会計担当", approvedByName: null, approvedAt: null, receiptUrl: null,
  allocations: [{ itemId: ITEM, name: "測定器", status: "receipt_submitted", version: 3, allocatedAmount: 6000 }],
};
const receivedEntry: GrantHistoryEntry = { ...pendingEntry, transactionId: "33333333-3333-4333-8333-333333333333", approvalStatus: "received", state: "received", approvedByName: "部長" };

const summary: ItemGrantSummary = {
  available: true, receivedTotal: 6000, pendingTotal: 6000, confirmedCount: 1, pendingCount: 1,
  historicalLinkCount: 2, correctionInProgress: true, history: [pendingEntry, receivedEntry],
};
const item = { id: ITEM, name: "測定器", status: "receipt_submitted", filing_locked: true, requested_amount: 15000, approved_amount: 10000 };

function render(props: Partial<Parameters<typeof GrantHistory>[0]> = {}) {
  return renderToStaticMarkup(createElement(GrantHistory, {
    item, summary, confirmedPurchaseTotal: 12000, canManage: true, isAdmin: false, controlsDisabled: false,
    onConfirm: vi.fn(), onCancel: vi.fn(), onVoid: vi.fn(), onComplete: vi.fn(), ...props,
  }));
}

describe("grant history (Q4 = C)", () => {
  it("shows actual received and pending money, never an expected amount", () => {
    const html = render();
    for (const text of ["実受領額", "入金確認待ち", "6,000", "部費負担（未完了時は暫定）", "受領見込みは自動計算しません", "修正中"]) expect(html).toContain(text);
    expect(html).not.toContain("受領見込み額");
    // 修正中 covers both partial installments and items moved back from 受領済.
    expect(html).toContain("分割入金の途中、または受領済から戻した品目");
    expect(html).not.toContain("受領済に戻すには");
    expect(html).not.toContain("按分");
  });

  it("gives 会計 confirm and cancel but only admins the recording-error correction", () => {
    const accounting = render();
    expect(accounting).toContain("入金を確認");
    expect(accounting).toContain(">取消<");
    expect(accounting).not.toContain("記録を訂正");
    expect(render({ isAdmin: true })).toContain("記録を訂正");
  });

  it("hides every action while data is being refreshed or for non-managers", () => {
    for (const html of [render({ controlsDisabled: true }), render({ canManage: false })]) {
      expect(html).not.toContain("入金を確認</button>");
      expect(html).not.toContain("記録を訂正");
    }
  });

  it("shows an error state instead of zero when grant data is unreadable", () => {
    expect(render({ summary: null })).toContain("入金情報を取得できませんでした");
    const hidden = render({ summary: { ...summary, available: false } });
    expect(hidden).toContain("入金情報は会計に確認してください");
    expect(hidden).not.toContain("修正中");
  });
});

describe("linked status preview with grants", () => {
  const evidence: SubsidyLinkedEvidence = {
    purchase_link_count: 1, confirmed_count: 1, confirmed_total: 12000, pending_count: 0, invalid_count: 0,
    rejected_count: 0, requested_amount: 15000, approved_amount: 10000, partial_purchase: false,
    partial_acknowledgement_required: false, grant_link_count: 2, filing_count: 1, next_filing_no: 2,
    received_total: 6000, pending_grant_total: 4000, pending_grant_count: 1, confirmed_grant_count: 1,
  };

  it("states actual received and pending grant totals", () => {
    const html = renderToStaticMarkup(createElement(LinkedStatusPreview, { evidence, to: "approved", filingLockedBefore: true, filingSnapshot: "none" }));
    for (const text of ["実受領額", "6,000", "入金確認待ち", "4,000"]) expect(html).toContain(text);
  });
});

describe("grant ledger rows", () => {
  it("never offer edit, delete or approval controls on grant transactions", () => {
    const access = { ...buildRoleAccess([]), isAdmin: true };
    const tx = { id: "t", created_by: "u", approval_status: "pending", transaction_kind: "income", subsidy_link: { role: "grant" } };
    const permissions = getTransactionRowPermissions(access, tx as never, { actorId: "u", isCurrentFiscalYear: true, isReadOnly: false });
    expect(Object.values(permissions).every((value) => value === false)).toBe(true);
  });
});

describe("audit display of grant RPCs", () => {
  it("labels grant operations on transactions and items", () => {
    expect(auditRecordSummary("transactions", null, { amount: 6000, _rpc: { name: "confirm_subsidy_grant", completion_flags: [{ subsidy_item_id: ITEM, complete: true }], overpayment_confirmed: true } }, TX))
      .toBe(`支援課入金の確認 / ${formatCurrency(6000)} / 受領完了 1品目 / 超過入金を確認`);
    expect(auditRecordSummary("transactions", null, { amount: 6000, _rpc: { name: "confirm_subsidy_grant", completion_flags: [] } }, TX))
      .toContain("分割入金として確認");
    expect(auditRecordSummary("transactions", null, { _rpc: { name: "void_subsidy_grant", recording_error_confirmed: true, reason: "重複" } }, TX))
      .toBe("入金確認の記録訂正 / 記録の誤りとして訂正（返金ではない） / 理由: 重複");
    expect(auditRecordSummary("subsidy_items", { status: "paid" }, { name: "測定器", status: "receipt_submitted", _rpc: { name: "void_subsidy_grant" } }, ITEM))
      .toContain("測定器 / 入金確認の記録訂正");
    expect(auditRecordSummary("subsidy_items", null, { name: "測定器", status: "paid", _rpc: { name: "complete_subsidy_grant_items", reason: "通知" } }, ITEM))
      .toContain("新しい入金なし / 理由: 通知");
  });
});
