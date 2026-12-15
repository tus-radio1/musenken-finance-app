import { describe, expect, it } from "vitest";
import {
  DEACTIVATION_BLOCK_HINTS,
  FINANCIAL_ACCOUNT_TYPES,
  FINANCIAL_ACCOUNT_TYPE_LABELS,
  createFinancialAccountSchema,
  deactivationBlock,
  financialAccountTypeLabel,
  findDefaultCashWalletId,
  renameFinancialAccountSchema,
  type ManagedWallet,
} from "@/lib/financial-accounts";

function wallet(overrides: Partial<ManagedWallet> & { id: string }): ManagedWallet {
  return { name: overrides.id, type: "cash", is_active: true, display_order: 10, ...overrides };
}

describe("type labels", () => {
  it("labels every type in Japanese", () => {
    expect(FINANCIAL_ACCOUNT_TYPES.map((type) => FINANCIAL_ACCOUNT_TYPE_LABELS[type])).toEqual([
      "金庫",
      "銀行口座",
      "その他",
    ]);
  });

  it("shows an unknown stored type as it is", () => {
    expect(financialAccountTypeLabel("bank")).toBe("銀行口座");
    expect(financialAccountTypeLabel("crypto")).toBe("crypto");
  });
});

describe("input schemas", () => {
  it("trims the name and accepts every type", () => {
    for (const type of FINANCIAL_ACCOUNT_TYPES) {
      expect(createFinancialAccountSchema.parse({ name: "  予備金庫  ", type })).toEqual({
        name: "予備金庫",
        type,
      });
    }
  });

  it("accepts a 50-character name and rejects 51", () => {
    expect(renameFinancialAccountSchema.safeParse({ name: "あ".repeat(50) }).success).toBe(true);
    expect(renameFinancialAccountSchema.safeParse({ name: "あ".repeat(51) }).success).toBe(false);
  });

  it.each([
    ["an empty name", { name: "", type: "cash" }],
    ["a blank name (ASCII and full-width spaces)", { name: " 　 ", type: "cash" }],
    ["a missing name", { type: "cash" }],
    ["an unknown type", { name: "x", type: "crypto" }],
    ["a missing type", { name: "x" }],
  ])("rejects %s on create", (_label, input) => {
    expect(createFinancialAccountSchema.safeParse(input).success).toBe(false);
  });

  it("ignores a type sent with a rename", () => {
    expect(renameFinancialAccountSchema.parse({ name: "新名", type: "bank" })).toEqual({ name: "新名" });
  });
});

describe("findDefaultCashWalletId", () => {
  it("picks the active cash wallet with the lowest display order", () => {
    const wallets = [
      wallet({ id: "b", display_order: 30 }),
      wallet({ id: "a", display_order: 20 }),
      wallet({ id: "bank", type: "bank", display_order: 1 }),
    ];

    expect(findDefaultCashWalletId(wallets)).toBe("a");
  });

  it("breaks a display-order tie by id", () => {
    expect(
      findDefaultCashWalletId([wallet({ id: "z" }), wallet({ id: "m" }), wallet({ id: "q" })]),
    ).toBe("m");
  });

  it("skips inactive cash wallets", () => {
    const wallets = [wallet({ id: "a", display_order: 1, is_active: false }), wallet({ id: "b", display_order: 2 })];

    expect(findDefaultCashWalletId(wallets)).toBe("b");
  });

  it("does not change when a cash wallet is appended at the end", () => {
    const before = [wallet({ id: "a", display_order: 10 })];
    const after = [...before, wallet({ id: "new", display_order: 20 })];

    expect(findDefaultCashWalletId(after)).toBe(findDefaultCashWalletId(before));
  });

  it("returns null when no cash wallet is active", () => {
    expect(findDefaultCashWalletId([])).toBeNull();
    expect(findDefaultCashWalletId([wallet({ id: "a", is_active: false }), wallet({ id: "b", type: "bank" })])).toBeNull();
  });
});

describe("deactivationBlock", () => {
  const cashA = wallet({ id: "a", display_order: 10 });
  const cashB = wallet({ id: "b", display_order: 20 });
  const bank = wallet({ id: "bank", type: "bank", display_order: 30 });

  it("blocks the last active cash wallet", () => {
    expect(deactivationBlock(cashA, [cashA, bank], 0)).toBe("last_active_cash");
  });

  it("does not count an inactive cash wallet as a remaining one", () => {
    expect(deactivationBlock(cashA, [cashA, { ...cashB, is_active: false }], 0)).toBe("last_active_cash");
  });

  it("allows a cash wallet when another cash wallet is active", () => {
    expect(deactivationBlock(cashA, [cashA, cashB], 0)).toBeNull();
  });

  it("blocks a wallet whose balance is not 0, positive or negative", () => {
    expect(deactivationBlock(bank, [cashA, bank], 100)).toBe("nonzero_balance");
    expect(deactivationBlock(bank, [cashA, bank], -1)).toBe("nonzero_balance");
  });

  it("allows a zero-balance non-cash wallet", () => {
    expect(deactivationBlock(bank, [cashA, bank], 0)).toBeNull();
  });

  it("leaves an unknown balance to the database", () => {
    expect(deactivationBlock(bank, [cashA, bank], null)).toBeNull();
  });

  it("never blocks reactivation", () => {
    expect(deactivationBlock({ ...cashA, is_active: false }, [cashA], 500)).toBeNull();
  });

  it("explains each block in Japanese", () => {
    expect(Object.keys(DEACTIVATION_BLOCK_HINTS).sort()).toEqual(["last_active_cash", "nonzero_balance"]);
  });
});
