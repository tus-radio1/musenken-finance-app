import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { SubsidyAllocationFields } from "@/components/transaction/subsidy-allocation-fields";
const item = { id: "one", name: "測定器", requested_amount: 10000, approved_amount: 8000 };
const render = (amount: number, allocated: number, allowAdd = true) => renderToStaticMarkup(createElement(SubsidyAllocationFields, {
  items: [item], allocations: [{ subsidy_item_id: item.id, allocated_amount: allocated }], onChange: () => {}, receiptAmount: amount, allowAdd,
}));
describe("allocation fields", () => {
  it("shows receipt, allocated and club-fee remainder separately", () => {
    const html = render(15000, 12000);
    for (const text of ["支援金品目への内訳", "領収書の金額", "15,000", "内訳の合計", "12,000", "支援金対象外の経費", "3,000", "部費で負担する部分", "申請額", "算定額"]) expect(html).toContain(text);
    expect(html).not.toContain('role="alert"');
  });
  it("shows over-allocation without capping to requested amount", () => {
    expect(render(10000, 12000)).toContain("内訳の合計が領収書の金額を超えています");
    expect(render(15000, 12000)).not.toContain("内訳の合計が領収書の金額を超えています");
  });
  it("hides allocation creation during flag-off maintenance", () => {
    const html = render(15000, 12000, false);
    expect(html).not.toContain("品目を追加"); expect(html).not.toContain("内訳を削除");
    expect(html).toContain("測定器");
  });
});
