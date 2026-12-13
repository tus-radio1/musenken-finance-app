import { describe, expect, it } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { canDecideLinkedPurchase, canEditLinkedPurchase, canDeleteLinkedPurchase, canLinkExistingPurchase, canLinkOwnExpenseToSubsidy, canUnlinkSubsidyPurchase } from "@/lib/roles/permissions";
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

describe("canLinkOwnExpenseToSubsidy (issue #215 row action)", () => {
  const own = { created_by: "owner", approval_status: "pending", transaction_kind: "expense", amount: -5000, isCurrentFiscalYear: true };
  const enabled = { enabled: true };
  it("shows for the creator's own pending, plain, current-year expense", () => {
    expect(canLinkOwnExpenseToSubsidy(member, own, "owner", enabled)).toBe(true);
    expect(canLinkOwnExpenseToSubsidy(member, { ...own, transaction_kind: null }, "owner", enabled)).toBe(true);
    // 会計 and admin act on their own expense through the same row action.
    expect(canLinkOwnExpenseToSubsidy(accounting, own, "owner", enabled)).toBe(true);
    expect(canLinkOwnExpenseToSubsidy(admin, own, "owner", enabled)).toBe(true);
  });
  it.each([
    ["another member's expense", { created_by: "other" }],
    ["an approved expense", { approval_status: "approved" }],
    ["a rejected expense", { approval_status: "rejected" }],
    ["a refunded expense", { approval_status: "refunded" }],
    ["income", { amount: 5000 }],
    ["a zero amount", { amount: 0 }],
    ["a transfer", { transaction_kind: "transfer" }],
    ["an expense that already has a purchase link", { subsidy_link: { role: "purchase" } }],
    ["an expense carrying a grant link", { subsidy_link: { role: "grant" } }],
    ["a legacy subsidy_item_id expense", { subsidy_item_id: "item" }],
    ["a past fiscal year", { isCurrentFiscalYear: false }],
    ["an unknown fiscal year", { isCurrentFiscalYear: undefined }],
  ])("hides for %s", (_name, patch) => {
    expect(canLinkOwnExpenseToSubsidy(member, { ...own, ...patch }, "owner", enabled)).toBe(false);
  });
  it("hides while the feature is off, for Tier 7 and without an actor", () => {
    expect(canLinkOwnExpenseToSubsidy(member, own, "owner", { enabled: false })).toBe(false);
    expect(canLinkOwnExpenseToSubsidy(tier7, own, "owner", enabled)).toBe(false);
    expect(canLinkOwnExpenseToSubsidy(member, own, "", enabled)).toBe(false);
  });
  it("keeps the manager dialog gate unchanged", () => {
    expect(canLinkExistingPurchase(member)).toBe(false);
  });
});

describe("canUnlinkSubsidyPurchase (issue #215 B2 row action)", () => {
  const linked = { created_by: "owner", approval_status: "pending", transaction_kind: "expense", subsidy_link: { role: "purchase", items: [{ id: "i" }] } };
  it("lets the creator unlink their own pending purchase only", () => {
    expect(canUnlinkSubsidyPurchase(member, linked, "owner")).toBe(true);
    expect(canUnlinkSubsidyPurchase(member, linked, "other")).toBe(false);
    expect(canUnlinkSubsidyPurchase(member, { ...linked, approval_status: "approved" }, "owner")).toBe(false);
  });
  it.each([accounting, admin])("lets 会計 / admin unlink a pending or an approved purchase, whoever created it", (access) => {
    expect(canUnlinkSubsidyPurchase(access, linked, "other")).toBe(true);
    expect(canUnlinkSubsidyPurchase(access, { ...linked, approval_status: "approved" }, "other")).toBe(true);
    expect(canUnlinkSubsidyPurchase(access, linked, "owner")).toBe(true);
  });
  it("treats a legacy accepted purchase with a recorded approver as confirmed, as the sibling RPCs do", () => {
    const accepted = { ...linked, approval_status: "accepted", approved_by: "boss", approved_at: "2026-12-01T00:00:00Z" };
    for (const access of [accounting, admin]) expect(canUnlinkSubsidyPurchase(access, accepted, "other")).toBe(true);
    expect(canUnlinkSubsidyPurchase(member, accepted, "owner")).toBe(false);
    for (const access of [accounting, admin]) expect(canUnlinkSubsidyPurchase(access, { ...accepted, approved_by: null }, "other")).toBe(false);
  });
  it("hides it from a non-admin for an expense known to be of a past fiscal year", () => {
    expect(canUnlinkSubsidyPurchase(member, { ...linked, isCurrentFiscalYear: false }, "owner")).toBe(false);
    expect(canUnlinkSubsidyPurchase(accounting, { ...linked, isCurrentFiscalYear: false }, "other")).toBe(false);
    expect(canUnlinkSubsidyPurchase(admin, { ...linked, isCurrentFiscalYear: false }, "other")).toBe(true);
    expect(canUnlinkSubsidyPurchase(member, { ...linked, isCurrentFiscalYear: true }, "owner")).toBe(true);
    expect(canUnlinkSubsidyPurchase(member, linked, "owner")).toBe(true);
  });
  it.each(["refunded", "rejected", "received", "accepted", null])("never offers it for a %s purchase", (status) => {
    for (const access of [member, accounting, admin]) {
      expect(canUnlinkSubsidyPurchase(access, { ...linked, approval_status: status }, "owner")).toBe(false);
    }
  });
  it("needs a purchase link with at least one item", () => {
    for (const subsidy_link of [null, undefined, { role: "grant", items: [{ id: "i" }] }, { role: "purchase", items: [] }]) {
      expect(canUnlinkSubsidyPurchase(admin, { ...linked, subsidy_link }, "other")).toBe(false);
    }
  });
  it("fails closed for Tier 7, transfers and an unknown actor", () => {
    expect(canUnlinkSubsidyPurchase(tier7, linked, "other")).toBe(false);
    expect(canUnlinkSubsidyPurchase(admin, { ...linked, transaction_kind: "transfer" }, "other")).toBe(false);
    expect(canUnlinkSubsidyPurchase(member, linked, "")).toBe(false);
  });
});
