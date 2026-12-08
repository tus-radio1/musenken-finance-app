import { describe, expect, it } from "vitest";
import { auditRecordSummary } from "@/lib/audit-log-display";
const labels = {
  record_subsidy_purchase: "支援金の購入登録", link_existing_subsidy_purchase: "既存経費の紐付け",
  update_linked_purchase: "購入内容の変更", delete_linked_purchase: "購入の削除", decide_linked_purchase: "購入の承認・却下・返金",
};
describe("purchase RPC audit labels", () => {
  it.each(Object.entries(labels))("labels %s", (name, label) => {
    expect(auditRecordSummary("transactions", {}, { _rpc: { name } }, "id")).toContain(label);
  });
  it("describes reason, allocations, reapproval, and combined confirmation", () => {
    const summary = auditRecordSummary("transactions", { allocations: [] }, {
      allocations: [{ subsidy_item_id: "item", allocated_amount: 1000 }],
      _rpc: { name: "update_linked_purchase", reason: "correction", reapproval_required: true, receipt_confirmations: [{ subsidy_item_id: "item" }] },
    }, "id");
    for (const text of ["理由: correction", "購入内訳の変更", "再承認", "領収書の同時確認"]) expect(summary).toContain(text);
  });
});
