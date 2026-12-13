import { describe, expect, it } from "vitest";
import {
  EXPENSE_SUBSIDY_BLOCK_MESSAGES,
  LINK_OWN_EXPENSE_RECEIPT_REQUIRED_MESSAGE,
  buildLinkOwnExpenseInput,
  EXPENSE_SUBSIDY_NOTICE_MESSAGES,
  classifyExpenseSubsidyItem,
  shouldShowSubsidyChecklist,
  toggleExpenseSubsidyAllocation,
} from "@/lib/expense-subsidy-items";
import { SUBSIDY_STATUS_DISPLAY } from "@/lib/status-display";

const groupA = "33333333-3333-4333-8333-333333333333";
const groupB = "44444444-4444-4444-8444-444444444444";
const item = (patch: Partial<Parameters<typeof classifyExpenseSubsidyItem>[0]> = {}) =>
  ({ status: "approved", ledger_mode: "linked", filing_locked: false, accounting_group_id: groupA, ...patch }) as Parameters<typeof classifyExpenseSubsidyItem>[0];

describe("classifyExpenseSubsidyItem", () => {
  it("links an approved, linked, unlocked item when no group is selected yet", () => {
    expect(classifyExpenseSubsidyItem(item(), "")).toEqual({ linkable: true });
    expect(classifyExpenseSubsidyItem(item(), null)).toEqual({ linkable: true });
  });

  it("links an item of the selected group", () => {
    expect(classifyExpenseSubsidyItem(item(), groupA)).toEqual({ linkable: true });
  });

  it("blocks an item of another group with the split-the-receipt hint", () => {
    expect(classifyExpenseSubsidyItem(item(), groupB)).toEqual({
      linkable: false, reason: "other_group", message: "会計グループが違うため別の経費申請に分けてください",
    });
  });

  it.each(["pending", "accounting_received", "application_in_progress"] as const)("links %s with the pre-approval notice (#215)", (status) => {
    const result = classifyExpenseSubsidyItem(item({ status }), groupA);
    expect(result).toEqual({ linkable: true, notice: "pre_approval" });
    expect(EXPENSE_SUBSIDY_NOTICE_MESSAGES.pre_approval).toBe("審査前の品目です。支援金が出なかった場合、この購入は部費で負担します");
  });

  it("gives no notice for a linkable item that passed the review", () => {
    expect(classifyExpenseSubsidyItem(item({ status: "approved" }), groupA)).not.toHaveProperty("notice");
  });

  it.each(["pending", "accounting_received", "application_in_progress"] as const)("still blocks a pre-approval item (%s) of another group, a locked one and a legacy one", (status) => {
    expect(classifyExpenseSubsidyItem(item({ status }), groupB)).toMatchObject({ linkable: false, reason: "other_group" });
    expect(classifyExpenseSubsidyItem(item({ status, filing_locked: true }), groupA)).toMatchObject({ linkable: false, reason: "locked" });
    expect(classifyExpenseSubsidyItem(item({ status, ledger_mode: "legacy_virtual" }), groupA)).toMatchObject({ linkable: false, reason: "legacy" });
    expect(classifyExpenseSubsidyItem(item({ status }), groupA, [groupB])).toMatchObject({ linkable: false, reason: "group_not_fileable" });
  });

  it("asks to consult 会計 once the receipt was received", () => {
    expect(classifyExpenseSubsidyItem(item({ status: "receipt_received" }), groupA)).toMatchObject({
      linkable: false, reason: "receipt_consult", message: "領収書受領済のため会計に相談してください",
    });
  });

  it("blocks a filed item (receipt_submitted, or approved with filing_locked)", () => {
    expect(classifyExpenseSubsidyItem(item({ status: "receipt_submitted", filing_locked: true }), groupA)).toMatchObject({ linkable: false, reason: "locked" });
    expect(classifyExpenseSubsidyItem(item({ filing_locked: true }), groupA)).toMatchObject({ linkable: false, reason: "locked", message: "支援課へ提出済みのため紐付けできません" });
  });

  it("blocks legacy items regardless of status", () => {
    for (const status of Object.keys(SUBSIDY_STATUS_DISPLAY) as (keyof typeof SUBSIDY_STATUS_DISPLAY)[]) {
      expect(classifyExpenseSubsidyItem(item({ status, ledger_mode: "legacy_virtual" }), groupA)).toMatchObject({ linkable: false, reason: "legacy", message: "会計が移行処理を行う品目です" });
    }
  });

  it.each(["rejected", "application_rejected", "unexecuted", "paid"] as const)("never links the terminal status %s", (status) => {
    expect(classifyExpenseSubsidyItem(item({ status }), groupA)).toMatchObject({ linkable: false, reason: "unavailable" });
  });

  it("reports the status reason before the group mismatch", () => {
    expect(classifyExpenseSubsidyItem(item({ status: "receipt_received" }), groupB)).toMatchObject({ reason: "receipt_consult" });
    expect(classifyExpenseSubsidyItem(item({ filing_locked: true }), groupB)).toMatchObject({ reason: "locked" });
  });

  it("blocks groups the applicant cannot file into", () => {
    expect(classifyExpenseSubsidyItem(item(), "", [groupB])).toMatchObject({ linkable: false, reason: "group_not_fileable" });
    expect(classifyExpenseSubsidyItem(item(), "", [groupA, groupB])).toEqual({ linkable: true });
  });

  it("exposes a non-empty message for every reason", () => {
    for (const message of Object.values(EXPENSE_SUBSIDY_BLOCK_MESSAGES)) expect(message.length).toBeGreaterThan(0);
  });

  it("matrix: only a pre-approval or approved status + linked + unlocked + matching group is linkable", () => {
    let linkable = 0;
    for (const status of Object.keys(SUBSIDY_STATUS_DISPLAY) as (keyof typeof SUBSIDY_STATUS_DISPLAY)[]) {
      for (const ledger_mode of ["linked", "legacy_virtual"]) {
        for (const filing_locked of [false, true]) {
          for (const selected of ["", groupA, groupB]) {
            const result = classifyExpenseSubsidyItem(item({ status, ledger_mode, filing_locked }), selected);
            if (!result.linkable) continue;
            linkable += 1;
            expect(["pending", "accounting_received", "application_in_progress", "approved"]).toContain(status);
            expect([ledger_mode, filing_locked]).toEqual(["linked", false]);
            expect(selected).not.toBe(groupB);
            expect(result.notice === "pre_approval").toBe(status !== "approved");
          }
        }
      }
    }
    // 4 linkable statuses x 2 selections (none, own group).
    expect(linkable).toBe(8);
  });
});

describe("toggleExpenseSubsidyAllocation", () => {
  it("adds a blank (0) allocation when checked, never prefilling an amount", () => {
    expect(toggleExpenseSubsidyAllocation([], "a", true)).toEqual([{ subsidy_item_id: "a", allocated_amount: 0 }]);
  });
  it("removes the allocation when unchecked and keeps the others", () => {
    const rows = [{ subsidy_item_id: "a", allocated_amount: 5 }, { subsidy_item_id: "b", allocated_amount: 7 }];
    expect(toggleExpenseSubsidyAllocation(rows, "a", false)).toEqual([rows[1]]);
  });
  it("does not duplicate an already checked item and does not mutate the input", () => {
    const rows = [{ subsidy_item_id: "a", allocated_amount: 5 }];
    const next = toggleExpenseSubsidyAllocation(rows, "a", true);
    expect(next).toHaveLength(1);
    expect(rows).toEqual([{ subsidy_item_id: "a", allocated_amount: 5 }]);
  });
});

describe("shouldShowSubsidyChecklist", () => {
  const shown = { isNew: true, hasPreset: false, enabled: true, itemCount: 1 };
  it("shows on a new expense with items while the flag is on", () => {
    expect(shouldShowSubsidyChecklist(shown)).toBe(true);
  });
  it.each([
    ["income", { isExpense: false }],
    ["flag off", { enabled: false }],
    ["no items (also what Tier 7 and flag off receive)", { itemCount: 0 }],
    ["an edit form", { isNew: false }],
    ["「購入を記録」 preset", { hasPreset: true }],
  ])("hides for %s", (_name, patch) => {
    expect(shouldShowSubsidyChecklist({ ...shown, ...patch })).toBe(false);
  });
});

describe("buildLinkOwnExpenseInput (row action payload)", () => {
  const items = [
    { id: "a", status: "accounting_received" as const, version: 3 },
    { id: "b", status: "approved" as const, version: 7 },
  ];
  const tx = { id: "tx", version: 4 };

  it("sends the transaction version and the item status and version the dialog was opened with", () => {
    const allocations = [{ subsidy_item_id: "b", allocated_amount: 500 }, { subsidy_item_id: "a", allocated_amount: 300 }];
    expect(buildLinkOwnExpenseInput(tx, items, allocations)).toEqual({
      transaction_id: "tx", expected_tx_version: 4, allocations,
      expected_items: [{ id: "b", status: "approved", version: 7 }, { id: "a", status: "accounting_received", version: 3 }],
    });
  });

  it("returns null with nothing checked, an unknown item or no transaction version", () => {
    expect(buildLinkOwnExpenseInput(tx, items, [])).toBeNull();
    expect(buildLinkOwnExpenseInput(tx, items, [{ subsidy_item_id: "zzz", allocated_amount: 1 }])).toBeNull();
    expect(buildLinkOwnExpenseInput({ id: "tx" }, items, [{ subsidy_item_id: "a", allocated_amount: 1 }])).toBeNull();
  });

  it("names the receipt requirement of the row action", () => {
    expect(LINK_OWN_EXPENSE_RECEIPT_REQUIRED_MESSAGE).toBe("領収書を添付してから紐付けてください");
  });
});
