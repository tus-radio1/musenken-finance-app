import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { ApprovalActions } from "@/components/approval-actions";
import { LedgerDesktopTable } from "@/components/ledger/ledger-desktop-table";
import { LedgerMobileCards } from "@/components/ledger/ledger-mobile-cards";

vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("@/app/actions", () => ({ updateTransactionStatus: vi.fn() }));
vi.mock("@/app/(authenticated)/subsidies/purchase-actions", () => ({ decideLinkedPurchase: vi.fn() }));
vi.mock("@/app/(authenticated)/subsidies/purchase-search-actions", () => ({ fetchSubsidyPurchaseFormOptions: vi.fn() }));
vi.mock("@/components/transaction-row-actions", () => ({ TransactionRowActions: () => null }));
vi.mock("@/lib/roles/permissions", async (importOriginal) => ({
  ...await importOriginal<typeof import("@/lib/roles/permissions")>(),
  getTransactionRowPermissions: vi.fn(() => ({ canEdit: false, canDelete: false, canApprove: false, canChangeApprovalStatus: false })),
  canDecideLinkedPurchase: vi.fn(() => true),
  canSelectTransactionWallet: vi.fn(() => false),
}));

const itemId = "22222222-2222-4222-8222-222222222222";
const secondItemId = "44444444-4444-4444-8444-444444444444";
const link = { role: "purchase" as const, items: [{ id: itemId, name: "測定器", status: "approved", version: 3,
  requested_amount: 30000, allocated_amount: 12000, confirmed_allocation_total: "12000" }] };
const props = {
  transactionId: "11111111-1111-4111-8111-111111111111", transactionVersion: 2,
  status: "pending", canApprove: true, canDecideLinked: true, isMyTransaction: false,
  subsidyLink: link,
};

const row = {
  id: props.transactionId, version: 2, date: "2026-12-08", created_by: "applicant", created_by_name: "申請者",
  description: "測定器", amount: -12000, approval_status: "pending", is_subsidy: false,
  subsidy_link: link, accounting_group_id: "33333333-3333-4333-8333-333333333333",
};
const ledgerProps = {
  rows: [row], currentProfileId: "accountant", access: {} as never, isCurrentFiscalYear: true,
  isReadOnly: false, categoriesForSelected: [], userRoleStr: "accounting" as const,
  walletSelectionAccounts: [], walletSelectionError: false,
};

beforeEach(() => vi.clearAllMocks());

describe("linked decisions", () => {
  it("offers linked approval and rejection for a nonself pending purchase", () => {
    const html = renderToStaticMarkup(createElement(ApprovalActions, props));
    expect(html).toContain("承認する"); expect(html).toContain("却下する");
  });
  it("offers reimbursement after approval", () => {
    const html = renderToStaticMarkup(createElement(ApprovalActions, { ...props, status: "approved" }));
    expect(html).toContain("返金済みにする");
  });
  it.each([{ isMyTransaction: true }, { canDecideLinked: false }, { transactionVersion: undefined }])("hides all decisions for self, missing permission or missing version", (patch) => {
    const html = renderToStaticMarkup(createElement(ApprovalActions, { ...props, ...patch }));
    expect(html).not.toContain("承認する"); expect(html).not.toContain("却下する"); expect(html).not.toContain("返金済みにする");
  });
});

it("renders the mobile case through the mobile card component", () => {
  // Which layout shows at which width is ResponsiveList's job
  // (tests/components/responsive-list.test.ts); here the card component must
  // render cards, not the table.
  const html = renderToStaticMarkup(createElement(LedgerMobileCards, ledgerProps));
  expect(html).toContain('data-slot="collapsible"');
  expect(html).not.toContain('data-slot="table"');
  expect(html).toContain("承認する");
});

it("renders the desktop case through the desktop table component", () => {
  const html = renderToStaticMarkup(createElement(LedgerDesktopTable, {
    ...ledgerProps, sort: null, onToggle: vi.fn(),
  }));
  expect(html).toContain('data-slot="table"');
  expect(html).toContain("承認する");
});

it("shows request and confirmed allocation amounts before partial-purchase acknowledgement", async () => {
  const { LinkedReceiptConfirmations } = await import("@/components/transaction/linked-decision-dialog");
  const fields = { link, confirmations: {}, partial: {}, pending: false, onConfirmationsChange: vi.fn(), onPartialChange: vi.fn() };
  const initial = renderToStaticMarkup(createElement(LinkedReceiptConfirmations, fields));
  expect(initial).toContain("申請額 ¥30,000");
  expect(initial).toContain("承認後の確認済み配分合計 ¥12,000");
  expect(initial).not.toContain("この取引での配分額");
  expect(initial).not.toContain("checked");
  expect(initial).not.toContain("一部購入であることを確認しました");
  const optedIn = renderToStaticMarkup(createElement(LinkedReceiptConfirmations, {
    ...fields, confirmations: { [itemId]: true },
  }));
  expect(optedIn).toContain("承認後の確認済み配分合計 ¥12,000");
  expect(optedIn).toContain("一部購入であることを確認しました");
  expect((optedIn.match(/checked=""/g) ?? []).length).toBe(1);
});

it("keeps confirmed totals separate for each linked item", async () => {
  const { LinkedReceiptConfirmations } = await import("@/components/transaction/linked-decision-dialog");
  const multiItemLink = {
    role: "purchase" as const,
    items: [
      { id: itemId, name: "品目A", status: "approved", requested_amount: 30000, allocated_amount: 3000, confirmed_allocation_total: "5000" },
      { id: secondItemId, name: "品目B", status: "approved", requested_amount: 40000, allocated_amount: 7000, confirmed_allocation_total: "11000" },
    ],
  };
  const html = renderToStaticMarkup(createElement(LinkedReceiptConfirmations, {
    link: multiItemLink, confirmations: {}, partial: {}, pending: false,
    onConfirmationsChange: vi.fn(), onPartialChange: vi.fn(),
  }));

  expect(html).toContain("品目A / 申請額 ¥30,000 / 承認後の確認済み配分合計 ¥5,000");
  expect(html).toContain("品目B / 申請額 ¥40,000 / 承認後の確認済み配分合計 ¥11,000");
  expect(html).not.toContain("¥10,000");
});

it("labels the current transaction allocation when confirmed totals are unavailable", async () => {
  const { LinkedReceiptConfirmations } = await import("@/components/transaction/linked-decision-dialog");
  const fallbackLink = { role: "purchase" as const, items: [{ ...link.items[0], confirmed_allocation_total: undefined }] };
  const html = renderToStaticMarkup(createElement(LinkedReceiptConfirmations, {
    link: fallbackLink, confirmations: {}, partial: {}, pending: false,
    onConfirmationsChange: vi.fn(), onPartialChange: vi.fn(),
  }));

  expect(html).toContain("この取引での配分額 ¥12,000");
  expect(html).not.toContain("配分合計");
});

it("warns about a pre-approval item in the approval confirmations (issue #215)", async () => {
  const { LinkedReceiptConfirmations } = await import("@/components/transaction/linked-decision-dialog");
  const mixed = { role: "purchase" as const, items: [
    { ...link.items[0], name: "品目A", status: "approved" },
    { ...link.items[0], id: secondItemId, name: "品目B", status: "accounting_received" },
  ] };
  const props = { confirmations: {}, partial: {}, pending: false, onConfirmationsChange: vi.fn(), onPartialChange: vi.fn() };
  const html = renderToStaticMarkup(createElement(LinkedReceiptConfirmations, { ...props, link: mixed }));

  expect(html).toContain("審査前の支援金品目を含みます。支援金が出なかった場合、この購入は部費で負担します");
  expect(html).toContain("品目B（受付済）");
  expect(html).not.toContain("品目A（");
  // Receipt confirmation is offered only for the item whose review passed.
  expect(html).toContain("領収書を確認済みにする（品目A）");
  expect(html).not.toContain("領収書を確認済みにする（品目B）");

  const decided = renderToStaticMarkup(createElement(LinkedReceiptConfirmations, { ...props, link }));
  expect(decided).not.toContain("審査前の支援金品目を含みます");
});
