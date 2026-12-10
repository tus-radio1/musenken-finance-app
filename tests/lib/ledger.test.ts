import { describe, it, expect } from "vitest";
import {
  calculateIncomeTotal,
  calculateExpenseTotal,
  calculateLedgerTotals,
  calculateClubLedgerSummary,
  synthesizeLedgerRows,
  type TransactionRow,
  type SubsidyItemData,
  type TransactionSubsidyLink,
} from "@/lib/ledger";
import {
  UNEXECUTED_ROW_REMARKS,
  UNEXECUTED_SUBSIDY_STATUS,
} from "@/lib/ledger-subsidy";

// ---------------------------------------------------------------------------
// calculateIncomeTotal
// ---------------------------------------------------------------------------

describe("calculateIncomeTotal", () => {
  it("sums positive amounts as income", () => {
    const rows = [{ amount: 1000 }, { amount: 2000 }, { amount: -500 }];
    expect(calculateIncomeTotal(rows)).toBe(3000);
  });

  it("returns 0 for empty array", () => {
    expect(calculateIncomeTotal([])).toBe(0);
  });

  it("treats zero as income", () => {
    const rows = [{ amount: 0 }, { amount: 100 }];
    expect(calculateIncomeTotal(rows)).toBe(100);
  });

  it("excludes transfers when excludeTransfers is true", () => {
    const rows = [
      { amount: 1000, transaction_kind: "income" },
      { amount: 500, transaction_kind: "transfer" },
    ];
    expect(calculateIncomeTotal(rows, { excludeTransfers: true })).toBe(1000);
  });

  it("filters by financialAccountId", () => {
    const rows = [
      { amount: 1000, financial_account_id: "a" },
      { amount: 2000, financial_account_id: "b" },
    ];
    expect(calculateIncomeTotal(rows, { financialAccountId: "a" })).toBe(1000);
  });
});

// ---------------------------------------------------------------------------
// calculateExpenseTotal
// ---------------------------------------------------------------------------

describe("calculateExpenseTotal", () => {
  it("sums absolute values of negative amounts", () => {
    const rows = [{ amount: -300 }, { amount: -700 }, { amount: 1000 }];
    expect(calculateExpenseTotal(rows)).toBe(1000);
  });

  it("returns 0 when no expenses", () => {
    const rows = [{ amount: 500 }];
    expect(calculateExpenseTotal(rows)).toBe(0);
  });

  it("returns 0 for empty array", () => {
    expect(calculateExpenseTotal([])).toBe(0);
  });

  it("excludes transfers when excludeTransfers is true", () => {
    const rows = [
      { amount: -500, transaction_kind: "expense" },
      { amount: -300, transaction_kind: "transfer" },
    ];
    expect(calculateExpenseTotal(rows, { excludeTransfers: true })).toBe(500);
  });
});

// ---------------------------------------------------------------------------
// calculateLedgerTotals
// ---------------------------------------------------------------------------

describe("calculateLedgerTotals", () => {
  it("computes income, expense, and budgetRemaining correctly", () => {
    const rows = [{ amount: 5000 }, { amount: -2000 }, { amount: -1000 }];
    const result = calculateLedgerTotals(rows, 10000, 500);
    expect(result.income).toBe(5000);
    expect(result.expense).toBe(3000);
    // budgetRemaining = budget + carryover + income - expense = 10000 + 500 + 5000 - 3000
    expect(result.budgetRemaining).toBe(12500);
  });

  it("handles zero budget and carryover", () => {
    const rows = [{ amount: 100 }, { amount: -50 }];
    const result = calculateLedgerTotals(rows, 0, 0);
    expect(result.income).toBe(100);
    expect(result.expense).toBe(50);
    expect(result.budgetRemaining).toBe(50);
  });

  it("handles empty rows", () => {
    const result = calculateLedgerTotals([], 5000, 1000);
    expect(result.income).toBe(0);
    expect(result.expense).toBe(0);
    expect(result.budgetRemaining).toBe(6000);
  });

  it("shows negative budgetRemaining when overspent", () => {
    const rows = [{ amount: -8000 }];
    const result = calculateLedgerTotals(rows, 5000, 0);
    expect(result.budgetRemaining).toBe(-3000);
  });
});

// ---------------------------------------------------------------------------
// synthesizeLedgerRows
// ---------------------------------------------------------------------------

describe("synthesizeLedgerRows", () => {
  const baseTx: TransactionRow = {
    id: "tx-1",
    date: "2025-04-01",
    amount: -1000,
    description: "test",
    accounting_group_id: "grp-1",
    approval_status: "approved",
    receipt_url: null,
    created_by: "user-1",
    approved_by: null,
    rejected_reason: null,
    remarks: null,
  };

  it("returns transactions as-is when no subsidies", () => {
    const result = synthesizeLedgerRows([baseTx], [], "grp-1");
    expect(result).toHaveLength(1);
    expect(result[0].id).toBe("tx-1");
  });

  it("generates expense and income rows for subsidy items", () => {
    const subsidy: SubsidyItemData = {
      id: "sub-1",
      name: "Test subsidy",
      requested_amount: 2000,
      approved_amount: 1500,
      actual_amount: 1200,
      created_at: "2025-04-05",
      applicant_id: "user-2",
      receipt_date: "2025-04-10",
      status: "approved",
    };

    const result = synthesizeLedgerRows([], [subsidy], "grp-1");
    expect(result).toHaveLength(2);

    const expenseRow = result.find((r) => r.id === "subsidy-expense-sub-1");
    expect(expenseRow).toBeDefined();
    expect(expenseRow!.amount).toBe(-1200);
    expect(expenseRow!.is_subsidy).toBe(true);

    const incomeRow = result.find((r) => r.id === "subsidy-income-sub-1");
    expect(incomeRow).toBeDefined();
    expect(incomeRow!.amount).toBe(1500);
    expect(incomeRow!.is_subsidy).toBe(true);
  });

  it("excludes transactions linked to processed subsidy items", () => {
    const linkedTx: TransactionRow = {
      ...baseTx,
      id: "tx-linked",
      subsidy_item_id: "sub-1",
    };

    const subsidy: SubsidyItemData = {
      id: "sub-1",
      name: "Linked subsidy",
      requested_amount: 1000,
      approved_amount: 800,
      actual_amount: 700,
      created_at: "2025-04-01",
      applicant_id: "user-1",
      receipt_date: null,
      status: "paid",
    };

    const result = synthesizeLedgerRows([linkedTx], [subsidy], "grp-1");
    // The linked transaction should be excluded, replaced by subsidy virtual rows
    const linkedFound = result.find((r) => r.id === "tx-linked");
    expect(linkedFound).toBeUndefined();
    // But subsidy rows should exist
    expect(result.some((r) => r.id.startsWith("subsidy-"))).toBe(true);
  });

  it("synthesizes receipt_received items and hides their linked raw transaction", () => {
    const linkedTx: TransactionRow = {
      ...baseTx,
      id: "tx-receipt-received",
      subsidy_item_id: "sub-receipt-received",
    };
    const subsidy: SubsidyItemData = {
      id: "sub-receipt-received",
      name: "Receipt received subsidy",
      requested_amount: 2000,
      approved_amount: 1500,
      actual_amount: 1200,
      created_at: "2025-04-05",
      applicant_id: "user-2",
      receipt_date: "2025-04-10",
      status: "receipt_received",
    };

    const result = synthesizeLedgerRows([linkedTx], [subsidy], "grp-1");

    expect(result.map((row) => row.id).sort()).toEqual([
      "subsidy-expense-sub-receipt-received",
      "subsidy-income-sub-receipt-received",
    ]);
  });

  it("sorts rows by date descending", () => {
    const tx1: TransactionRow = { ...baseTx, id: "old", date: "2025-01-01" };
    const tx2: TransactionRow = { ...baseTx, id: "new", date: "2025-06-01" };
    const result = synthesizeLedgerRows([tx1, tx2], []);
    expect(result[0].id).toBe("new");
    expect(result[1].id).toBe("old");
  });
});

// ---------------------------------------------------------------------------
// synthesizeLedgerRows: dual mode and the legacy 未執行 rule (Issue #90 PR4)
// ---------------------------------------------------------------------------

describe("synthesizeLedgerRows dual mode", () => {
  const tx = (overrides: Partial<TransactionRow>): TransactionRow => ({
    id: "tx",
    date: "2026-05-01",
    amount: -100,
    description: "purchase",
    accounting_group_id: "grp-1",
    approval_status: "refunded",
    receipt_url: null,
    created_by: "user-1",
    approved_by: null,
    rejected_reason: null,
    remarks: null,
    ...overrides,
  });
  const item = (overrides: Partial<SubsidyItemData>): SubsidyItemData => ({
    id: "sub",
    name: "Microphone",
    requested_amount: 3000,
    approved_amount: 2000,
    actual_amount: 2198,
    created_at: "2026-05-02",
    applicant_id: "user-2",
    receipt_date: null,
    status: UNEXECUTED_SUBSIDY_STATUS,
    ...overrides,
  });

  it("U1: an unexecuted item with actual > 0 yields one labelled expense row and no income", () => {
    const result = synthesizeLedgerRows([], [item({})], "grp-1");

    expect(result).toEqual([
      {
        id: "subsidy-expense-sub",
        date: "2026-05-02",
        amount: -2198,
        description: "[未執行] Microphone",
        accounting_group_id: "grp-1",
        approval_status: "refunded",
        receipt_url: null,
        created_by: "user-2",
        approved_by: null,
        rejected_reason: null,
        remarks: "支援金の対象外（未執行）。購入額を班の支出として計上",
        is_subsidy: true,
        subsidy_id: "sub",
        subsidy_status: "unexecuted",
      },
    ]);
    expect(UNEXECUTED_ROW_REMARKS).toBe("支援金の対象外（未執行）。購入額を班の支出として計上");
  });

  it.each([
    ["U2 actual 0", 0],
    ["U3 actual null", null],
    ["negative actual", -50],
  ])("%s: an unexecuted item yields no row", (_label, actual) => {
    expect(synthesizeLedgerRows([], [item({ actual_amount: actual })], "grp-1")).toEqual([]);
  });

  it("U4: the FK transaction of an unexecuted item is hidden when the virtual row replaces it", () => {
    const fk = tx({ id: "tx-fk", amount: -500, subsidy_item_id: "sub" });

    const result = synthesizeLedgerRows([fk], [item({ actual_amount: 500 })], "grp-1");

    expect(result.map((row) => row.id)).toEqual(["subsidy-expense-sub"]);
    expect(result[0].amount).toBe(-500);
  });

  it("U5: the FK transaction of an unexecuted item stays when no virtual row exists", () => {
    const fk = tx({ id: "tx-fk", amount: -700, subsidy_item_id: "sub" });

    const result = synthesizeLedgerRows([fk], [item({ actual_amount: 0 })], "grp-1");

    expect(result.map((row) => row.id)).toEqual(["tx-fk"]);
  });

  it("U6: the rule applies whatever fiscal year the item belongs to (no FY logic in TS)", () => {
    const pastItem = item({ created_at: "2024-06-01", actual_amount: 900 });

    const result = synthesizeLedgerRows([], [pastItem], "grp-1");

    expect(result.map((row) => [row.id, row.amount])).toEqual([["subsidy-expense-sub", -900]]);
  });

  it("treats an item without ledger_mode as legacy (old fixtures)", () => {
    const legacy = item({ status: "approved", actual_amount: 1200, approved_amount: 1500 });
    expect(legacy).not.toHaveProperty("ledger_mode");

    const result = synthesizeLedgerRows([], [legacy], "grp-1");

    expect(result.map((row) => row.id).sort()).toEqual(["subsidy-expense-sub", "subsidy-income-sub"]);
  });

  it("keeps the existing expense label for the four executed statuses", () => {
    const result = synthesizeLedgerRows(
      [], [item({ status: "receipt_submitted", actual_amount: 1200, approved_amount: 1500 })], "grp-1",
    );

    const expense = result.find((row) => row.id === "subsidy-expense-sub");
    expect(expense?.description).toBe("[支援金支出] Microphone");
    expect(expense?.remarks).toBe("支援金対象の支出");
    expect(expense).not.toHaveProperty("subsidy_status");
  });

  it("L1: a linked item produces no virtual rows and its transactions pass through", () => {
    const linked = item({ status: "approved", actual_amount: 5000, approved_amount: 4000, ledger_mode: "linked" });
    const purchase = tx({ id: "tx-purchase", amount: -5000 });

    const result = synthesizeLedgerRows([purchase], [linked], "grp-1");

    expect(result.map((row) => row.id)).toEqual(["tx-purchase"]);
  });

  it("matches the conversion preview rows when a legacy item becomes linked", () => {
    const legacy = item({ status: "approved", actual_amount: 2198, approved_amount: 2000, ledger_mode: "legacy_virtual" });
    const before = synthesizeLedgerRows([], [legacy], "grp-1");
    const after = synthesizeLedgerRows([], [{ ...legacy, ledger_mode: "linked" }], "grp-1");
    const removed = before.filter((row) => !after.some((kept) => kept.id === row.id));

    expect(removed.map((row) => ({ description: row.description, amount: row.amount }))).toEqual([
      { description: "[支援金支出] Microphone", amount: -2198 },
      { description: "[支援金収入] Microphone", amount: 2000 },
    ]);
    expect(after).toEqual([]);
  });

  it("does not hide FK transactions that point at a linked item", () => {
    const linked = item({ status: "paid", ledger_mode: "linked" });
    const fk = tx({ id: "tx-fk", subsidy_item_id: "sub" });

    expect(synthesizeLedgerRows([fk], [linked], "grp-1").map((row) => row.id)).toEqual(["tx-fk"]);
  });
});

// ---------------------------------------------------------------------------
// Totals with subsidy links (Issue #90 PR4)
// ---------------------------------------------------------------------------

describe("totals with subsidy links", () => {
  const purchaseLink: TransactionSubsidyLink = {
    role: "purchase",
    items: [
      { id: "x", name: "X", status: "approved" },
      { id: "y", name: "Y", status: "approved" },
    ],
  };
  const grantLink: TransactionSubsidyLink = {
    role: "grant",
    items: [{ id: "x", name: "X", status: "approved" }],
  };

  it("excludes a grant-linked income row from ledger totals until it is received", () => {
    const pending = [{ amount: 6000, approval_status: "pending", subsidy_link: grantLink }];
    const received = [{ amount: 6000, approval_status: "received", subsidy_link: grantLink }];

    expect(calculateLedgerTotals(pending, 10000, 0)).toEqual({ income: 0, expense: 0, budgetRemaining: 10000 });
    expect(calculateLedgerTotals(received, 10000, 0)).toEqual({ income: 6000, expense: 0, budgetRemaining: 16000 });
  });

  it("counts a purchase split across two items once", () => {
    const rows = [{ amount: -12000, approval_status: "refunded", subsidy_link: purchaseLink }];

    expect(calculateLedgerTotals(rows, 20000, 0)).toEqual({ income: 0, expense: 12000, budgetRemaining: 8000 });
  });

  it("excludes an unreceived grant from club income and still counts the purchase as expense", () => {
    const rows = [
      { amount: 6000, approval_status: "approved", transaction_kind: "income", financial_account_id: "cash", subsidy_link: grantLink },
      { amount: 1000, approval_status: "approved", transaction_kind: "income", financial_account_id: "cash" },
      { amount: -3000, approval_status: "refunded", transaction_kind: "expense", financial_account_id: "cash", subsidy_link: purchaseLink },
    ];

    // Wallet balances are computed by get_wallet_balances (Issue #67), which
    // counts the approved grant row like any other approved row.
    const summary = calculateClubLedgerSummary(rows);

    expect(summary.income).toBe(1000);
    expect(summary.expense).toBe(3000);
  });

  it("counts a received grant as club income", () => {
    const rows = [
      { amount: 6000, approval_status: "received", transaction_kind: "income", subsidy_link: grantLink },
    ];

    expect(calculateClubLedgerSummary(rows).income).toBe(6000);
  });
});
