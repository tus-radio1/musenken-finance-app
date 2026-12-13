// @vitest-environment jsdom
import { createElement } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { UnlinkSubsidyDialog } from "@/components/transaction/unlink-subsidy-dialog";

const refresh = vi.fn();
const unlink = vi.fn();
const toastError = vi.fn();
const toastSuccess = vi.fn();
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh }) }));
vi.mock("sonner", () => ({ toast: { error: (m: string) => toastError(m), success: (m: string) => toastSuccess(m) } }));
vi.mock("@/app/(authenticated)/subsidies/purchase-actions", () => ({ unlinkSubsidyPurchase: (input: unknown) => unlink(input) }));

const itemA = "11111111-1111-4111-8111-111111111111";
const itemB = "22222222-2222-4222-8222-222222222222";
const link = {
  role: "purchase" as const,
  items: [
    { id: itemA, name: "測定器", status: "accounting_received", version: 3, allocated_amount: 9000 },
    { id: itemB, name: "アンテナ", status: "approved", version: 5, allocated_amount: 3000 },
  ],
};
const pending = { id: "99999999-9999-4999-8999-999999999999", version: 4, approval_status: "pending", subsidy_link: link };
const approved = { ...pending, approval_status: "approved" };

const onOpenChange = vi.fn();
const renderDialog = (transaction: Parameters<typeof UnlinkSubsidyDialog>[0]["transaction"] = pending) =>
  render(createElement(UnlinkSubsidyDialog, { open: true, onOpenChange, transaction }));
const submitButton = () => screen.getByRole("button", { name: "紐付けを外す" }) as HTMLButtonElement;

beforeEach(() => { vi.clearAllMocks(); unlink.mockResolvedValue({ success: true, data: {} }); });
afterEach(cleanup);

describe("UnlinkSubsidyDialog", () => {
  it("says the expense stays as an ordinary expense and lists what is removed", () => {
    renderDialog();
    expect(screen.getByText("支援金の紐付けをすべて外しますか")).toBeTruthy();
    expect(screen.getByText(/経費申請は通常の経費（部費で負担）として残ります/)).toBeTruthy();
    const list = screen.getByRole("list", { name: "外す紐付け" });
    expect(list.textContent).toContain("測定器");
    expect(list.textContent).toContain("￥9,000");
    expect(list.textContent).toContain("アンテナ");
  });

  it("needs neither a reason nor a confirmation for a pending expense, and sends a null reason", async () => {
    renderDialog();
    expect(screen.queryByLabelText("理由")).toBeNull();
    expect(submitButton().disabled).toBe(false);
    fireEvent.click(submitButton());
    await waitFor(() => expect(unlink).toHaveBeenCalledTimes(1));
    expect(unlink).toHaveBeenCalledWith({
      transaction_id: pending.id,
      expected_tx_version: 4,
      expected_items: [
        { id: itemA, status: "accounting_received", version: 3 },
        { id: itemB, status: "approved", version: 5 },
      ],
      reason: null,
    });
    await waitFor(() => expect(toastSuccess).toHaveBeenCalledWith("支援金の紐付けを外しました"));
    expect(refresh).toHaveBeenCalled();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("requires a reason and the confirmation for an approved expense, and says the approval is kept", async () => {
    renderDialog(approved);
    expect(screen.getByText(/承認はそのまま保持され/)).toBeTruthy();
    expect(submitButton().disabled).toBe(true);
    fireEvent.change(screen.getByLabelText("理由"), { target: { value: "  申請を取り下げた  " } });
    expect(submitButton().disabled).toBe(true);
    const box = screen.getByRole("checkbox", { name: /承認された経費申請から紐付けを外すことを確認しました/ });
    fireEvent.click(box);
    expect(submitButton().disabled).toBe(false);
    fireEvent.change(screen.getByLabelText("理由"), { target: { value: "   " } });
    expect(submitButton().disabled).toBe(true);
    fireEvent.change(screen.getByLabelText("理由"), { target: { value: "  申請を取り下げた  " } });
    fireEvent.click(submitButton());
    await waitFor(() => expect(unlink).toHaveBeenCalledTimes(1));
    expect(unlink).toHaveBeenCalledWith(expect.objectContaining({ expected_tx_version: 4, reason: "申請を取り下げた" }));
  });

  it("treats a legacy accepted purchase with an approver like an approved one: reason and confirmation required", () => {
    renderDialog({ ...pending, approval_status: "accepted", approved_by: "boss", approved_at: "2026-12-01T00:00:00Z" });
    expect(screen.getByLabelText("理由")).toBeTruthy();
    expect(submitButton().disabled).toBe(true);
    cleanup();
    renderDialog({ ...pending, approval_status: "accepted" });
    expect(screen.queryByLabelText("理由")).toBeNull();
  });

  it("cannot submit without a transaction version or item expectations, and says to reload", () => {
    renderDialog({ ...pending, version: undefined });
    expect(screen.getByRole("alert").textContent).toBe("購入情報を再読み込みしてください");
    expect(submitButton().disabled).toBe(true);
    cleanup();
    renderDialog({ ...pending, subsidy_link: { role: "purchase", items: [{ id: itemA, name: "測定器", status: null }] } });
    expect(submitButton().disabled).toBe(true);
    fireEvent.click(submitButton());
    expect(unlink).not.toHaveBeenCalled();
  });

  it.each(["subsidy_purchase_conflict", "subsidy_status_conflict", "subsidy_purchase_not_found", "subsidy_item_not_found"])("closes and reloads on %s", async (errorKey) => {
    unlink.mockResolvedValue({ error: "更新されています", errorKey });
    renderDialog();
    fireEvent.click(submitButton());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith("更新されています"));
    expect(refresh).toHaveBeenCalled();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  it("stays open for any other refusal so the actor can read the reason", async () => {
    unlink.mockResolvedValue({ error: "この経費申請の紐付けを外す権限がありません", errorKey: "subsidy_purchase_permission_denied" });
    renderDialog();
    fireEvent.click(submitButton());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith("この経費申請の紐付けを外す権限がありません"));
    expect(refresh).not.toHaveBeenCalled();
    expect(onOpenChange).not.toHaveBeenCalled();
  });

  it("reports a thrown request without closing", async () => {
    unlink.mockRejectedValue(new Error("network"));
    renderDialog();
    fireEvent.click(submitButton());
    await waitFor(() => expect(toastError).toHaveBeenCalledWith("購入操作に失敗しました。再読み込みしてください"));
    expect(onOpenChange).not.toHaveBeenCalled();
  });

  it("closes without calling the action on cancel", () => {
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "キャンセル" }));
    expect(onOpenChange).toHaveBeenCalledWith(false);
    expect(unlink).not.toHaveBeenCalled();
  });
});
