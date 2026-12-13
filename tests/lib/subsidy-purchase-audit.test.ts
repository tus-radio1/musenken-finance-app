import { describe, expect, it } from "vitest";
import { auditRecordSummary } from "@/lib/audit-log-display";
const labels = {
  record_subsidy_purchase: "支援金の購入登録", link_existing_subsidy_purchase: "既存経費の紐付け",
  update_linked_purchase: "購入内容の変更", delete_linked_purchase: "購入の削除", decide_linked_purchase: "購入の承認・却下・返金",
  unlink_subsidy_purchase: "支援金の紐付けをすべて外す",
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
  it("describes an unlink of an approved expense: reason, removed breakdown and the kept approval", () => {
    const summary = auditRecordSummary("transactions", { allocations: [{ subsidy_item_id: "item", allocated_amount: 1000 }] }, {
      allocations: [], _rpc: { name: "unlink_subsidy_purchase", reason: "取り下げ", approval_preserved: true, actor_scope: "manager" },
    }, "id");
    for (const text of ["支援金の紐付けをすべて外す", "理由: 取り下げ", "承認は保持", "購入内訳の変更"]) expect(summary).toContain(text);
  });
  it("marks an unlink of the actor's own expense", () => {
    expect(auditRecordSummary("transactions", {}, { _rpc: { name: "unlink_subsidy_purchase", self_involved: true } }, "id")).toContain("本人の経費申請");
    expect(auditRecordSummary("transactions", {}, { _rpc: { name: "unlink_subsidy_purchase", self_involved: false } }, "id")).not.toContain("本人の経費申請");
  });
  it("does not claim a kept approval for a pending unlink or for other operations", () => {
    const pending = auditRecordSummary("transactions", {}, { _rpc: { name: "unlink_subsidy_purchase", approval_preserved: false } }, "id");
    expect(pending).not.toContain("承認は保持");
    const link = auditRecordSummary("transactions", {}, { _rpc: { name: "link_existing_subsidy_purchase", approval_preserved: true } }, "id");
    expect(link).not.toContain("承認は保持");
  });
});
