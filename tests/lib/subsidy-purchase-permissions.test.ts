import { describe, expect, it } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { canDecideLinkedPurchase, canEditLinkedPurchase, canDeleteLinkedPurchase, canLinkExistingPurchase } from "@/lib/roles/permissions";
const member = buildRoleAccess([]);
const accounting = buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]);
const admin = buildRoleAccess([{ name: "Admin", type: "admin", accountingGroupId: null }]);
const tier7 = { ...admin, isTier7: true };
const tx = { created_by: "owner", approval_status: "pending", transaction_kind: "expense" };
describe("dedicated linked permissions", () => {
  it.each([admin, accounting])("forbids every self-decision, permits nonself approval/refund and manager attachment", (access) => {
    expect(canDecideLinkedPurchase(access, tx, "owner")).toBe(false);
    expect(canDecideLinkedPurchase(access, tx, "other")).toBe(true);
    expect(canDecideLinkedPurchase(access, { ...tx, approval_status: "approved" }, "other")).toBe(true);
    expect(canDecideLinkedPurchase(access, { ...tx, approval_status: "refunded" }, "other")).toBe(false);
    expect(canLinkExistingPurchase(access)).toBe(true);
  });
  it("limits owner changes to pending and blocks refunded edits/deletion and rejected resubmission", () => {
    expect(canEditLinkedPurchase(member, tx, "owner")).toBe(true);
    expect(canDeleteLinkedPurchase(member, tx, "owner")).toBe(true);
    expect(canEditLinkedPurchase(member, tx, "other")).toBe(false);
    for (const access of [member, accounting, admin]) {
      expect(canEditLinkedPurchase(access, { ...tx, approval_status: "refunded" }, "owner")).toBe(false);
      expect(canDeleteLinkedPurchase(access, { ...tx, approval_status: "refunded" }, "owner")).toBe(false);
      expect(canEditLinkedPurchase(access, { ...tx, approval_status: "rejected" }, "owner")).toBe(false);
    }
    expect(canDeleteLinkedPurchase(accounting, { ...tx, approval_status: "rejected" }, "other")).toBe(true);
  });
  it("fails closed for Tier 7 even with admin and for transfers", () => {
    expect(canDecideLinkedPurchase(tier7, tx, "other")).toBe(false);
    expect(canEditLinkedPurchase(tier7, tx, "owner")).toBe(false);
    expect(canDeleteLinkedPurchase(tier7, tx, "owner")).toBe(false);
    expect(canLinkExistingPurchase(tier7)).toBe(false);
    expect(canDecideLinkedPurchase(admin, { ...tx, transaction_kind: "transfer" }, "other")).toBe(false);
    expect(canLinkExistingPurchase(member)).toBe(false);
  });
});
