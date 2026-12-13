// @vitest-environment jsdom
import { createElement } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { TransactionRowActions } from "@/components/transaction-row-actions";

vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));
vi.mock("@/app/actions", () => ({ deleteTransaction: vi.fn() }));
vi.mock("@/app/(authenticated)/subsidies/purchase-actions", () => ({
  deleteLinkedPurchase: vi.fn(), linkExistingSubsidyPurchase: vi.fn(), unlinkSubsidyPurchase: vi.fn(),
}));
vi.mock("@/components/transaction-form", () => ({ TransactionForm: () => null }));

const groupA = "33333333-3333-4333-8333-333333333333";
const item = {
  id: "11111111-1111-4111-8111-111111111111", name: "測定器", status: "accounting_received" as const, version: 3,
  accounting_group_id: groupA, requested_amount: 10000, approved_amount: null, ledger_mode: "linked", filing_locked: false,
};
const transaction = {
  id: "99999999-9999-4999-8999-999999999999", version: 2, date: "2026-12-10", created_by: "me", description: "部品購入",
  amount: -5000, approval_status: "pending", accounting_group_id: groupA, receipt_url: "me/receipt.pdf",
};
const linkSubsidy = { items: [item], groups: [{ id: groupA, name: "班A" }] };

function openMenu(): void {
  fireEvent.keyDown(screen.getByRole("button", { name: "メニューを開く" }), { key: "Enter" });
}

afterEach(cleanup);

describe("TransactionRowActions: 支援金品目に紐付け (issue #215)", () => {
  it("offers the action even without edit or delete rights, and opens the checklist dialog", () => {
    render(createElement(TransactionRowActions, { transaction, categories: [], canEdit: false, canDelete: false, linkSubsidy }));
    openMenu();
    const action = screen.getByRole("menuitem", { name: /支援金品目に紐付け/ });
    expect(action.getAttribute("aria-disabled")).not.toBe("true");
    fireEvent.click(action);
    expect(screen.getByRole("dialog")).toBeTruthy();
    expect(screen.getByRole("checkbox", { name: /測定器/ })).toBeTruthy();
  });

  it("disables the action with the reason while no receipt is attached", () => {
    render(createElement(TransactionRowActions, { transaction: { ...transaction, receipt_url: null }, categories: [], canEdit: true, canDelete: false, linkSubsidy }));
    openMenu();
    const action = screen.getByRole("menuitem", { name: /支援金品目に紐付け/ });
    expect(action.getAttribute("aria-disabled")).toBe("true");
    expect(screen.getByText("領収書を添付してから紐付けてください")).toBeTruthy();
  });

  it("does not render the action or the menu without linkSubsidy", () => {
    const { container } = render(createElement(TransactionRowActions, { transaction, categories: [], canEdit: false, canDelete: false }));
    expect(container.innerHTML).toBe("");
    cleanup();
    render(createElement(TransactionRowActions, { transaction, categories: [], canEdit: false, canDelete: true }));
    openMenu();
    expect(screen.queryByRole("menuitem", { name: /支援金品目に紐付け/ })).toBeNull();
  });
});

describe("TransactionRowActions: 支援金の紐付けを外す (issue #215 B2)", () => {
  const linkedTx = {
    ...transaction,
    subsidy_link: { role: "purchase" as const, items: [{ id: item.id, name: "測定器", status: "accounting_received", version: 3, allocated_amount: 3000 }] },
  };

  it("offers the action when allowed, even without edit or delete rights, and opens the confirmation", () => {
    render(createElement(TransactionRowActions, { transaction: linkedTx, categories: [], canEdit: false, canDelete: false, canUnlink: true }));
    openMenu();
    const action = screen.getByRole("menuitem", { name: /支援金の紐付けを外す/ });
    expect(action.getAttribute("aria-disabled")).not.toBe("true");
    fireEvent.click(action);
    expect(screen.getByRole("dialog")).toBeTruthy();
    expect(screen.getByText("支援金の紐付けをすべて外しますか")).toBeTruthy();
    expect(screen.getByText(/経費申請は通常の経費（部費で負担）として残ります/)).toBeTruthy();
  });

  it("does not render the action or the menu when canUnlink is off", () => {
    const { container } = render(createElement(TransactionRowActions, { transaction: linkedTx, categories: [], canEdit: false, canDelete: false }));
    expect(container.innerHTML).toBe("");
    cleanup();
    render(createElement(TransactionRowActions, { transaction: linkedTx, categories: [], canEdit: true, canDelete: false }));
    openMenu();
    expect(screen.queryByRole("menuitem", { name: /支援金の紐付けを外す/ })).toBeNull();
  });

  it.each([
    ["unexecuted", "未執行の品目が含まれています"],
    ["receipt_received", "領収書受領済の品目が含まれています"],
    ["paid", "提出済みまたは受領済みの品目が含まれているため、外せません"],
  ])("disables the action with the reason when a %s item is linked", (status, reason) => {
    const tx = { ...linkedTx, subsidy_link: { role: "purchase" as const, items: [{ ...linkedTx.subsidy_link.items[0], status }] } };
    render(createElement(TransactionRowActions, { transaction: tx, categories: [], canEdit: false, canDelete: false, canUnlink: true }));
    openMenu();
    const action = screen.getByRole("menuitem", { name: /支援金の紐付けを外す/ });
    expect(action.getAttribute("aria-disabled")).toBe("true");
    expect(screen.getByText(new RegExp(reason))).toBeTruthy();
  });

  it("shows the action next to edit and delete on the same menu", () => {
    render(createElement(TransactionRowActions, { transaction: linkedTx, categories: [], canEdit: true, canDelete: true, canUnlink: true }));
    openMenu();
    for (const name of [/編集/, /支援金の紐付けを外す/, /削除/]) expect(screen.getByRole("menuitem", { name })).toBeTruthy();
  });
});
