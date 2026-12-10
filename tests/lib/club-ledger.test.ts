import { describe, it, expect } from "vitest";
import {
  calculateIncomeTotal,
  calculateExpenseTotal,
  calculateClubLedgerSummary,
  selectWalletBalancesForDisplay,
  type WalletBalance,
} from "@/lib/ledger";
import {
  canViewClubLedger,
  canCreateClubTransaction,
  canManageFinancialAccounts,
} from "@/lib/roles/permissions";
import type { RoleAccessContext } from "@/lib/roles/types";

// ---------------------------------------------------------------------------
// calculateClubLedgerSummary
// ---------------------------------------------------------------------------

describe("calculateClubLedgerSummary", () => {
  it("computes income and expense excluding transfers", () => {
    const rows = [
      { amount: 5000, transaction_kind: "income", financial_account_id: "cash", approval_status: "approved" },
      { amount: -2000, transaction_kind: "expense", financial_account_id: "cash", approval_status: "approved" },
      { amount: 3000, transaction_kind: "transfer", financial_account_id: "cash", approval_status: "approved" },
      { amount: -3000, transaction_kind: "transfer", financial_account_id: "bank", approval_status: "approved" },
    ];

    const result = calculateClubLedgerSummary(rows);
    expect(result.income).toBe(5000);
    expect(result.expense).toBe(2000);
    expect(result.balance).toBe(3000);
  });

  it("excludes pending and rejected rows from income/expense", () => {
    const rows = [
      { amount: 1000, transaction_kind: "income", financial_account_id: "cash", approval_status: "approved" },
      { amount: 2000, transaction_kind: "income", financial_account_id: "cash", approval_status: "pending" },
      { amount: -500, transaction_kind: "expense", financial_account_id: "cash", approval_status: "rejected" },
    ];

    const result = calculateClubLedgerSummary(rows);
    expect(result.income).toBe(1000);
    expect(result.expense).toBe(0);
  });

  it("does not derive wallet balances from the selected group's rows (Issue #67)", () => {
    const rows = [
      { amount: 10000, transaction_kind: "income", financial_account_id: "cash", approval_status: "approved" },
    ];

    const result = calculateClubLedgerSummary(rows);
    expect(result).not.toHaveProperty("walletBalances");
  });

  it("calculates transfer total from positive approved transfer amounts", () => {
    const rows = [
      { amount: 3000, transaction_kind: "transfer", financial_account_id: "cash", approval_status: "approved" },
      { amount: -3000, transaction_kind: "transfer", financial_account_id: "bank", approval_status: "approved" },
      { amount: 2000, transaction_kind: "transfer", financial_account_id: "cash", approval_status: "pending" },
    ];

    const result = calculateClubLedgerSummary(rows);
    // Only the approved positive transfer counts
    expect(result.transferTotal).toBe(3000);
  });

  it("handles empty rows", () => {
    expect(calculateClubLedgerSummary([])).toEqual({
      income: 0,
      expense: 0,
      balance: 0,
      transferTotal: 0,
    });
  });
});

// ---------------------------------------------------------------------------
// selectWalletBalancesForDisplay (balances come from get_wallet_balances)
// ---------------------------------------------------------------------------

describe("selectWalletBalancesForDisplay", () => {
  const cash: WalletBalance = { id: "cash", name: "金庫", is_active: true, balance: 9000 };
  const bank: WalletBalance = { id: "bank", name: "銀行口座", is_active: true, balance: 3000 };

  it("shows every active wallet and totals them", () => {
    const result = selectWalletBalancesForDisplay([cash, bank]);
    expect(result.wallets).toEqual([cash, bank]);
    expect(result.total).toBe(12000);
  });

  it("shows an active wallet even when its balance is zero", () => {
    const empty = { ...bank, balance: 0 };
    const result = selectWalletBalancesForDisplay([cash, empty]);
    expect(result.wallets).toEqual([cash, empty]);
    expect(result.total).toBe(9000);
  });

  it("shows an inactive wallet that still holds money and counts it in the total", () => {
    const retired: WalletBalance = { id: "old", name: "旧口座", is_active: false, balance: 1500 };
    const result = selectWalletBalancesForDisplay([cash, bank, retired]);
    expect(result.wallets).toEqual([cash, bank, retired]);
    expect(result.total).toBe(13500);
  });

  it("shows an inactive wallet with a negative balance", () => {
    const overdrawn: WalletBalance = { id: "old", name: "旧口座", is_active: false, balance: -200 };
    const result = selectWalletBalancesForDisplay([cash, overdrawn]);
    expect(result.wallets).toEqual([cash, overdrawn]);
    expect(result.total).toBe(8800);
  });

  it("hides an inactive wallet with a zero balance", () => {
    const retired: WalletBalance = { id: "old", name: "旧口座", is_active: false, balance: 0 };
    const result = selectWalletBalancesForDisplay([cash, retired]);
    expect(result.wallets).toEqual([cash]);
    expect(result.total).toBe(9000);
  });

  it("keeps the RPC order", () => {
    const result = selectWalletBalancesForDisplay([bank, cash]);
    expect(result.wallets.map((w) => w.id)).toEqual(["bank", "cash"]);
  });

  it("handles no wallets", () => {
    expect(selectWalletBalancesForDisplay([])).toEqual({ wallets: [], total: 0 });
  });
});

// ---------------------------------------------------------------------------
// Transfer exclusion in aggregate helpers
// ---------------------------------------------------------------------------

describe("aggregate helpers with transfers", () => {
  it("excludeTransfers filters out transfer rows from income total", () => {
    const rows = [
      { amount: 1000, transaction_kind: "income" },
      { amount: 500, transaction_kind: "transfer" },
      { amount: 200, transaction_kind: "income" },
    ];
    expect(calculateIncomeTotal(rows, { excludeTransfers: true })).toBe(1200);
    expect(calculateIncomeTotal(rows)).toBe(1700);
  });

  it("excludeTransfers filters out transfer rows from expense total", () => {
    const rows = [
      { amount: -1000, transaction_kind: "expense" },
      { amount: -500, transaction_kind: "transfer" },
    ];
    expect(calculateExpenseTotal(rows, { excludeTransfers: true })).toBe(1000);
    expect(calculateExpenseTotal(rows)).toBe(1500);
  });

  it("financialAccountId filter works with transfers", () => {
    const rows = [
      { amount: 1000, financial_account_id: "cash", transaction_kind: "income" },
      { amount: 2000, financial_account_id: "bank", transaction_kind: "income" },
      { amount: 500, financial_account_id: "cash", transaction_kind: "transfer" },
    ];
    expect(
      calculateIncomeTotal(rows, {
        financialAccountId: "cash",
        excludeTransfers: true,
      }),
    ).toBe(1000);
  });
});

// ---------------------------------------------------------------------------
// Permission helpers
// ---------------------------------------------------------------------------

describe("club ledger permissions", () => {
  const adminAccess: RoleAccessContext = {
    roles: [{ name: "admin", type: "admin", accountingGroupId: null }],
    isTier7: false,
    isAdmin: true,
    hasAccountingRole: false,
    canManageMembers: true,
    groupRoleTypes: {},
  };

  const accountingAccess: RoleAccessContext = {
    roles: [{ name: "会計", type: "accounting", accountingGroupId: null }],
    isTier7: false,
    isAdmin: false,
    hasAccountingRole: true,
    canManageMembers: true,
    groupRoleTypes: {},
  };

  const generalAccess: RoleAccessContext = {
    roles: [{ name: "一般", type: "general", accountingGroupId: "grp-1" }],
    isTier7: false,
    isAdmin: false,
    hasAccountingRole: false,
    canManageMembers: false,
    groupRoleTypes: { "grp-1": ["general"] },
  };

  describe("canViewClubLedger", () => {
    it("returns true for admin", () => {
      expect(canViewClubLedger(adminAccess)).toBe(true);
    });

    it("returns true for accounting", () => {
      expect(canViewClubLedger(accountingAccess)).toBe(true);
    });

    it("returns false for general user", () => {
      expect(canViewClubLedger(generalAccess)).toBe(false);
    });
  });

  describe("canCreateClubTransaction", () => {
    it("returns true for admin", () => {
      expect(canCreateClubTransaction(adminAccess)).toBe(true);
    });

    it("returns true for accounting", () => {
      expect(canCreateClubTransaction(accountingAccess)).toBe(true);
    });

    it("returns false for general user", () => {
      expect(canCreateClubTransaction(generalAccess)).toBe(false);
    });
  });

  describe("canManageFinancialAccounts", () => {
    it("returns true for admin", () => {
      expect(canManageFinancialAccounts(adminAccess)).toBe(true);
    });

    it("returns false for accounting", () => {
      expect(canManageFinancialAccounts(accountingAccess)).toBe(false);
    });

    it("returns false for general user", () => {
      expect(canManageFinancialAccounts(generalAccess)).toBe(false);
    });
  });
});
