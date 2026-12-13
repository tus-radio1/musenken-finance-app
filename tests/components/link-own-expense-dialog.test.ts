// @vitest-environment jsdom
import { createElement } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { LinkOwnExpenseDialog } from "@/components/transaction/link-own-expense-dialog";
import type { ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";

const refresh = vi.fn();
const linkExisting = vi.fn();
const toastError = vi.fn();
const toastSuccess = vi.fn();
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh }) }));
vi.mock("sonner", () => ({ toast: { error: (m: string) => toastError(m), success: (m: string) => toastSuccess(m) } }));
vi.mock("@/app/(authenticated)/subsidies/purchase-actions", () => ({ linkExistingSubsidyPurchase: (input: unknown) => linkExisting(input) }));

const groupA = "33333333-3333-4333-8333-333333333333";
const groupB = "44444444-4444-4444-8444-444444444444";
const groups = [{ id: groupA, name: "班A" }, { id: groupB, name: "班B" }];
const base: ExpenseSubsidyItem = {
  id: "11111111-1111-4111-8111-111111111111", name: "測定器", status: "accounting_received", version: 3, accounting_group_id: groupA,
  requested_amount: 10000, approved_amount: null, ledger_mode: "linked", filing_locked: false,
};
const items: ExpenseSubsidyItem[] = [
  base,
  { ...base, id: "22222222-2222-4222-8222-222222222222", name: "アンテナ", status: "approved", version: 5, approved_amount: 8000 },
  { ...base, id: "55555555-5555-4555-8555-555555555555", name: "他班の品", accounting_group_id: groupB },
];
const transaction = { id: "99999999-9999-4999-8999-999999999999", version: 4, amount: -15000, description: "部品購入", accounting_group_id: groupA };

const onOpenChange = vi.fn();
const renderDialog = (list = items, itemsLoadError = false) => render(createElement(LinkOwnExpenseDialog, { open: true, onOpenChange, transaction, items: list, groups, itemsLoadError }));
const box = (name: string) => screen.getByRole("checkbox", { name: new RegExp(name) }) as HTMLButtonElement;
const submitButton = () => screen.getByRole("button", { name: "紐付ける" }) as HTMLButtonElement;

beforeEach(() => { vi.clearAllMocks(); linkExisting.mockResolvedValue({ success: true, data: {} }); });
afterEach(cleanup);

describe("LinkOwnExpenseDialog", () => {
  it("says the empty state only when the read succeeded, and reports a read failure otherwise", () => {
    renderDialog([]);
    expect(screen.getByText("紐付けできる支援金の申請がありません")).toBeTruthy();
    cleanup();
    renderDialog([], true);
    expect(screen.queryByText("紐付けできる支援金の申請がありません")).toBeNull();
    expect(screen.getByRole("alert").textContent).toBe("支援金品目の取得に失敗しました。再読み込みしてください");
    expect(submitButton().disabled).toBe(true);
  });

  it("fixes the group to the expense's own: items of another group are disabled with the hint", () => {
    renderDialog();
    expect(box("測定器").disabled).toBe(false);
    expect(box("アンテナ").disabled).toBe(false);
    expect(box("他班の品").disabled).toBe(true);
    expect(screen.getByText("会計グループが違うため別の経費申請に分けてください")).toBeTruthy();
    fireEvent.click(box("測定器"));
    expect(box("他班の品").disabled).toBe(true);
  });

  it("shows the pre-approval notice for an item before the review only", () => {
    renderDialog();
    // 測定器 only: アンテナ passed the review, 他班の品 is blocked by its group instead.
    expect(screen.getAllByText("審査前の品目です。支援金が出なかった場合、この購入は部費で負担します")).toHaveLength(1);
  });

  it("blocks submit until every checked item has an amount, and shows the club-fee remainder", () => {
    renderDialog();
    expect(submitButton().disabled).toBe(true);
    fireEvent.click(box("測定器"));
    expect(submitButton().disabled).toBe(true);
    fireEvent.change(screen.getByLabelText("内訳金額（測定器）"), { target: { value: "9000" } });
    expect(submitButton().disabled).toBe(false);
    expect(screen.getByText(/領収書の金額: ¥15,000/)).toBeTruthy();
    expect(screen.getByText(/支援金対象外の経費: ¥6,000（部費で負担する部分）/)).toBeTruthy();
    fireEvent.change(screen.getByLabelText("内訳金額（測定器）"), { target: { value: "16000" } });
    expect(submitButton().disabled).toBe(true);
    expect(screen.getByRole("alert").textContent).toBe("内訳の合計が領収書の金額を超えています");
  });

  it("submits the transaction version and the item versions through the existing action, then refreshes", async () => {
    renderDialog();
    fireEvent.click(box("測定器"));
    fireEvent.click(box("アンテナ"));
    fireEvent.change(screen.getByLabelText("内訳金額（測定器）"), { target: { value: "9000" } });
    fireEvent.change(screen.getByLabelText("内訳金額（アンテナ）"), { target: { value: "3000" } });
    fireEvent.click(submitButton());
    await waitFor(() => expect(linkExisting).toHaveBeenCalledTimes(1));
    expect(linkExisting).toHaveBeenCalledWith({
      transaction_id: transaction.id,
      expected_tx_version: 4,
      allocations: [
        { subsidy_item_id: base.id, allocated_amount: 9000 },
        { subsidy_item_id: items[1].id, allocated_amount: 3000 },
      ],
      expected_items: [
        { id: base.id, status: "accounting_received", version: 3 },
        { id: items[1].id, status: "approved", version: 5 },
      ],
    });
    await waitFor(() => expect(toastSuccess).toHaveBeenCalledWith("支援金品目に紐付けました"));
    expect(refresh).toHaveBeenCalled();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it.each(["subsidy_purchase_conflict", "subsidy_status_conflict"])("closes and refreshes on %s", async (errorKey) => {
    linkExisting.mockResolvedValue({ error: "更新されています", errorKey });
    renderDialog();
    fireEvent.click(box("測定器"));
    fireEvent.change(screen.getByLabelText("内訳金額（測定器）"), { target: { value: "9000" } });
    fireEvent.click(submitButton());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith("更新されています"));
    expect(refresh).toHaveBeenCalled();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("stays open for any other error so the applicant can fix the input", async () => {
    linkExisting.mockResolvedValue({ error: "この購入を操作する権限がありません", errorKey: "subsidy_purchase_permission_denied" });
    renderDialog();
    fireEvent.click(box("測定器"));
    fireEvent.change(screen.getByLabelText("内訳金額（測定器）"), { target: { value: "9000" } });
    fireEvent.click(submitButton());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith("この購入を操作する権限がありません"));
    expect(refresh).not.toHaveBeenCalled();
    expect(onOpenChange).not.toHaveBeenCalled();
  });

  it("explains an empty list instead of showing an empty checklist", () => {
    renderDialog([]);
    expect(screen.getByText("紐付けできる支援金の申請がありません")).toBeTruthy();
    expect(submitButton().disabled).toBe(true);
  });
});
