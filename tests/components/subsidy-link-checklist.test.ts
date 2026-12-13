// @vitest-environment jsdom
import { createElement, useState } from "react";
import { afterEach, describe, expect, it } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { SubsidyLinkChecklist } from "@/components/transaction/subsidy-link-checklist";
import type { ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";
import type { PurchaseAllocation } from "@/lib/subsidy-purchase";

const teamId = "33333333-3333-4333-8333-333333333333";
const otherId = "44444444-4444-4444-8444-444444444444";
const groups = [{ id: teamId, name: "班A" }, { id: otherId, name: "班B" }];
const base: ExpenseSubsidyItem = {
  id: "i1", name: "測定器", status: "approved", version: 1, accounting_group_id: teamId,
  requested_amount: 10000, approved_amount: 8000, ledger_mode: "linked", filing_locked: false,
};
const items: ExpenseSubsidyItem[] = [
  base,
  { ...base, id: "i2", name: "アンテナ" },
  { ...base, id: "i3", name: "審査待ちの品", status: "application_in_progress" },
  { ...base, id: "i4", name: "他班の品", accounting_group_id: otherId },
  { ...base, id: "i5", name: "旧方式の品", ledger_mode: "legacy_virtual" },
  { ...base, id: "i6", name: "受領済の品", status: "receipt_received" },
  { ...base, id: "i7", name: "提出済の品", filing_locked: true },
];

afterEach(cleanup);

/** Mimics the form: the checklist owns nothing, the parent holds group + allocations. */
function Harness({ receiptAmount = 15000, initialGroup = "", list = items }: { receiptAmount?: number; initialGroup?: string; list?: ExpenseSubsidyItem[] }) {
  const [allocations, setAllocations] = useState<PurchaseAllocation[]>([]);
  const [group, setGroup] = useState(initialGroup);
  return createElement("div", null,
    createElement("output", { "data-testid": "group" }, group),
    createElement(SubsidyLinkChecklist, { items: list, allocations, onChange: setAllocations, selectedGroupId: group, onSelectGroup: setGroup, groups, receiptAmount }));
}
const box = (name: string) => screen.getByRole("checkbox", { name: new RegExp(name) });

describe("SubsidyLinkChecklist", () => {
  it("lists every item before a group is chosen, with linkable ones enabled", () => {
    render(createElement(Harness));
    expect(screen.getAllByRole("checkbox")).toHaveLength(items.length);
    expect((box("測定器") as HTMLButtonElement).disabled).toBe(false);
    expect((box("アンテナ") as HTMLButtonElement).disabled).toBe(false);
    expect((box("他班の品") as HTMLButtonElement).disabled).toBe(false);
  });

  it("disables non-linkable items with the reason", () => {
    render(createElement(Harness));
    for (const [name, reason] of [
      ["旧方式の品", "会計が移行処理を行う品目です"],
      ["受領済の品", "領収書受領済のため会計に相談してください"],
      ["提出済の品", "支援課へ提出済みのため紐付けできません"],
    ] as const) {
      expect((box(name) as HTMLButtonElement).disabled).toBe(true);
      expect(screen.getByText(reason)).toBeTruthy();
    }
  });

  it("lists a pre-approval item as linkable with the notice", () => {
    render(createElement(Harness));
    expect((box("審査待ちの品") as HTMLButtonElement).disabled).toBe(false);
    expect(screen.getByText("審査前の品目です。支援金が出なかった場合、この購入は部費で負担します")).toBeTruthy();
    expect(screen.getAllByText(/審査前の品目です/)).toHaveLength(1);
  });

  it("sets the group from the first checked item and disables other-group items", () => {
    render(createElement(Harness));
    fireEvent.click(box("他班の品"));
    expect(screen.getByTestId("group").textContent).toBe(otherId);
    expect((box("測定器") as HTMLButtonElement).disabled).toBe(true);
    expect(screen.getAllByText("会計グループが違うため別の経費申請に分けてください").length).toBe(3);
    expect((box("他班の品") as HTMLButtonElement).disabled).toBe(false);
  });

  it("lets a checked item be unchecked and does not change an already chosen group", () => {
    render(createElement(Harness, { initialGroup: teamId }));
    expect((box("他班の品") as HTMLButtonElement).disabled).toBe(true);
    fireEvent.click(box("測定器"));
    expect(screen.getByTestId("group").textContent).toBe(teamId);
    fireEvent.click(box("測定器"));
    expect(screen.queryByLabelText("内訳金額（測定器）")).toBeNull();
  });

  it("shows a blank amount for a checked item and never prefills it", () => {
    render(createElement(Harness));
    fireEvent.click(box("測定器"));
    const amount = screen.getByLabelText("内訳金額（測定器）") as HTMLInputElement;
    expect(amount.value).toBe("");
    expect(amount.required).toBe(true);
    expect(amount.getAttribute("aria-invalid")).toBe("true");
    expect(screen.getByText("実際に支払った金額を入力してください（算定額ではありません）")).toBeTruthy();
    fireEvent.change(amount, { target: { value: "500" } });
    expect(amount.getAttribute("aria-invalid")).toBe("false");
    expect(screen.queryByText(/入力してください/)).toBeNull();
    fireEvent.change(amount, { target: { value: "" } });
    expect(screen.getByLabelText("数量（測定器）")).toBeTruthy();
    expect(screen.getByLabelText("単価（測定器）")).toBeTruthy();
    expect(screen.getByLabelText("購入メモ（測定器）")).toBeTruthy();
    expect(screen.queryByLabelText("内訳金額（アンテナ）")).toBeNull();
  });

  it("computes the club-fee remainder from two items and warns on over-allocation", () => {
    render(createElement(Harness, { receiptAmount: 15000 }));
    fireEvent.click(box("測定器"));
    fireEvent.click(box("アンテナ"));
    fireEvent.change(screen.getByLabelText("内訳金額（測定器）"), { target: { value: "8000" } });
    fireEvent.change(screen.getByLabelText("内訳金額（アンテナ）"), { target: { value: "4000" } });
    expect(screen.getByText(/内訳の合計: ¥12,000/)).toBeTruthy();
    expect(screen.getByText(/支援金対象外の経費: ¥3,000（部費で負担する部分）/)).toBeTruthy();
    expect(screen.queryByRole("alert")).toBeNull();
    fireEvent.change(screen.getByLabelText("内訳金額（アンテナ）"), { target: { value: "9000" } });
    expect(screen.getByRole("alert").textContent).toBe("内訳の合計が領収書の金額を超えています");
  });

  it("blocks groups the applicant cannot file into", () => {
    render(createElement(Harness, { list: [{ ...base, accounting_group_id: "99999999-9999-4999-8999-999999999999" }] }));
    expect((box("測定器") as HTMLButtonElement).disabled).toBe(true);
    expect(screen.getByText("この会計グループには経費を申請できません")).toBeTruthy();
  });
});
