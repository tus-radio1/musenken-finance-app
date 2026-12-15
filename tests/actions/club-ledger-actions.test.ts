import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { createSupabaseMock } from "../helpers/supabase-mock";

const CLUB = "e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5";
const WALLET = "44444444-4444-4444-8444-444444444444";
const OTHER_WALLET = "55555555-5555-4555-8555-555555555555";
const ACTOR = "11111111-1111-4111-8111-111111111111";
let roleName: string;
let db: ReturnType<typeof createSupabaseMock>;
const rpc = vi.fn();

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => ACTOR }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: async () => ({
    ok: true,
    context: { supabase: { ...db.client, rpc }, profileId: ACTOR },
    access: buildRoleAccess([{ name: roleName, type: "general", accountingGroupId: null }]),
  }),
}));
const {
  fetchLedgerTransactions,
  fetchWalletBalances,
  fetchFinancialAccounts,
  createTransfer,
  updateTransfer,
  deleteTransfer,
} =
  await import("@/app/(authenticated)/ledger/actions");

beforeEach(() => {
  rpc.mockReset();
  db = createSupabaseMock((call) => {
    switch (call.table) {
      case "accounting_groups": return { data: { id: CLUB, type: "club" } };
      case "transactions": return { data: [{
        id: "33333333-3333-4333-8333-333333333333", date: "2026-05-01", amount: 100,
        description: "Club income", accounting_group_id: CLUB, approval_status: "received",
        created_by: ACTOR, financial_account_id: WALLET, transaction_kind: "income",
      }] };
      case "financial_accounts": return { data: [{ id: WALLET, name: "金庫" }] };
      case "budgets": return { data: { amount: 1000, carryover_amount: 100 } };
      default: return { data: [] };
    }
  });
});

describe.each(["部長", "副部長"])("club ledger for %s", (name) => {
  beforeEach(() => { roleName = name; });

  it("reads club transactions with wallet names, budget and read-only row metadata", async () => {
    const balances = [{ id: WALLET, name: "金庫", is_active: true, balance: 100 }];
    rpc.mockResolvedValue({ data: balances, error: null });
    const result = await fetchLedgerTransactions({ accountingGroupId: CLUB, fyYear: 2026 });
    expect(result).toMatchObject({
      data: [expect.objectContaining({ description: "Club income", accounting_group_type: "club", financial_account_name: "金庫" })],
      budgetAmount: 1000, carryoverAmount: 100,
      walletBalances: balances,
    });
    // Issue #67: read-only officers get the cross-group balance read, never a write RPC.
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("get_wallet_balances", { p_fiscal_year_id: 2026 });
    expect(db.calls.map((call) => call.table)).toEqual(expect.arrayContaining([
      "accounting_groups", "transactions", "subsidy_items", "budgets", "financial_accounts",
    ]));
    expect(await fetchFinancialAccounts()).toHaveProperty("data");
  });

  it("rejects transfer creation before calling the write RPC", async () => {
    expect(await createTransfer({ date: "2026-05-01", amount: 100,
      fromAccountId: WALLET, toAccountId: OTHER_WALLET, description: "移動",
    })).toHaveProperty("error");
    expect(rpc).not.toHaveBeenCalled();
  });
});

it("denies club ledger access to a general member before reading transactions", async () => {
  roleName = "一般部員";
  expect(await fetchLedgerTransactions({ accountingGroupId: CLUB, fyYear: 2026 }))
    .toEqual({ error: "アクセス権限がありません" });
  expect(db.calls.map((call) => call.table)).toEqual(["accounting_groups"]);
});

describe("fetchWalletBalances (Issue #194)", () => {
  it("returns the club-wide balances for a viewer of the club ledger", async () => {
    roleName = "部長";
    const balances = [{ id: WALLET, name: "金庫", is_active: true, balance: "250" }];
    rpc.mockResolvedValue({ data: balances, error: null });

    const result = await fetchWalletBalances({ fyYear: 2026 });

    expect(result).toEqual({
      walletBalances: [{ id: WALLET, name: "金庫", is_active: true, balance: 250 }],
    });
    expect(rpc).toHaveBeenCalledWith("get_wallet_balances", { p_fiscal_year_id: 2026 });
    expect(db.calls).toEqual([]);
  });

  it("reads without a fiscal year cut-off when none is given", async () => {
    roleName = "会計";
    rpc.mockResolvedValue({ data: [], error: null });

    expect(await fetchWalletBalances({})).toEqual({ walletBalances: [] });
    expect(rpc).toHaveBeenCalledWith("get_wallet_balances", {});
  });

  it("denies a general member before calling the RPC", async () => {
    roleName = "一般部員";

    expect(await fetchWalletBalances({ fyYear: 2026 })).toEqual({ error: "アクセス権限がありません" });
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects an invalid fiscal year before calling the RPC", async () => {
    roleName = "会計";

    expect(await fetchWalletBalances({ fyYear: 2026.5 })).toEqual({ error: "入力データが不正です" });
    expect(rpc).not.toHaveBeenCalled();
  });

  it("reports an error instead of zero balances when the RPC fails", async () => {
    roleName = "会計";
    rpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    const logged = vi.spyOn(console, "error").mockImplementation(() => undefined);

    expect(await fetchWalletBalances({ fyYear: 2026 })).toEqual({ error: "データの取得に失敗しました" });
    expect(logged).toHaveBeenCalled();
    logged.mockRestore();
  });
});

describe("createTransfer fiscal year (Issue #66)", () => {
  beforeEach(() => { roleName = "会計"; });

  it("reports a missing fiscal year when the RPC rejects the transfer date", async () => {
    rpc.mockResolvedValue({
      data: null,
      error: { message: "No fiscal year covers the transfer date", code: "22023" },
    });

    const result = await createTransfer({ date: "2199-05-01", amount: 100,
      fromAccountId: WALLET, toAccountId: OTHER_WALLET, description: "移動",
    });

    expect(result).toEqual({ error: "取引日に対応する会計年度がありません" });
    expect(rpc).toHaveBeenCalledWith("create_transfer", expect.objectContaining({ p_date: "2199-05-01" }));
  });

  it("keeps the generic error for other RPC failures", async () => {
    rpc.mockResolvedValue({ data: null, error: { message: "db down", code: "XX000" } });

    const result = await createTransfer({ date: "2026-05-01", amount: 100,
      fromAccountId: WALLET, toAccountId: OTHER_WALLET, description: "移動",
    });

    expect(result).toEqual({ error: "資金移動の作成に失敗しました" });
  });
});

const TRANSFER = "66666666-6666-4666-8666-666666666666";
const updateParams = {
  transferId: TRANSFER,
  expectedFromVersion: 2,
  expectedToVersion: 3,
  date: "2026-05-01",
  amount: 700,
  fromAccountId: WALLET,
  toAccountId: OTHER_WALLET,
  description: "移動",
  remarks: "メモ",
};
const deleteParams = { transferId: TRANSFER, expectedFromVersion: 2, expectedToVersion: 3 };

describe("createTransfer error mapping (Issue #71)", () => {
  beforeEach(() => { roleName = "会計"; });

  it.each([
    ["transfer_past_fiscal_year", "42501", "過年度の資金移動を登録できるのは管理者のみです"],
    ["Transfer wallet must be active", "22023", "有効な財布を選択してください"],
    ["Accounting system user not configured", "P0002", "会計アカウントが設定されていません。管理者に連絡してください。"],
  ])("maps %s", async (message, code, expected) => {
    rpc.mockResolvedValue({ data: null, error: { message, code } });
    expect(await createTransfer({ date: "2026-05-01", amount: 100,
      fromAccountId: WALLET, toAccountId: OTHER_WALLET, description: "移動",
    })).toEqual({ error: expected });
  });
});

describe("createTransfer receipt guard errors (Issue #183)", () => {
  beforeEach(() => { roleName = "会計"; });

  it.each([
    ["receipt_not_owned", "42501", "自分でアップロードした書類だけ添付できます"],
    ["receipt_object_missing", "23514", "添付する書類が見つかりません。もう一度アップロードしてください"],
    ["receipt_object_invalid", "23514", "書類の形式またはサイズが正しくありません"],
    ["receipt_upload_unverified", "23514", "書類のアップロードが完了していません。もう一度アップロードしてください"],
  ])("maps %s", async (message, code, expected) => {
    rpc.mockResolvedValue({ data: null, error: { message, code } });
    expect(await createTransfer({ date: "2026-05-01", amount: 100,
      fromAccountId: WALLET, toAccountId: OTHER_WALLET, description: "移動",
      receiptUrl: `${ACTOR}/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf`,
    })).toEqual({ error: expected });
  });
});

describe("updateTransfer (Issue #71)", () => {
  beforeEach(() => { roleName = "会計"; });

  it("calls update_transfer with both legs' expected versions", async () => {
    rpc.mockResolvedValue({ data: TRANSFER, error: null });

    expect(await updateTransfer(updateParams)).toEqual({ success: true });
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("update_transfer", {
      p_transfer_id: TRANSFER,
      p_expected_from_version: 2,
      p_expected_to_version: 3,
      p_date: "2026-05-01",
      p_amount: 700,
      p_from_account_id: WALLET,
      p_to_account_id: OTHER_WALLET,
      p_description: "移動",
      p_remarks: "メモ",
    });
  });

  it("falls back to the SQL default when remarks are omitted", async () => {
    rpc.mockResolvedValue({ data: TRANSFER, error: null });
    await updateTransfer({ ...updateParams, remarks: null });
    expect(rpc).toHaveBeenCalledWith("update_transfer", expect.objectContaining({ p_remarks: undefined }));
  });

  it.each([
    ["same wallets", { toAccountId: WALLET }],
    ["zero amount", { amount: 0 }],
    ["missing version", { expectedFromVersion: 0 }],
    ["bad id", { transferId: "nope" }],
  ])("rejects invalid input (%s) before the RPC", async (_label, override) => {
    expect(await updateTransfer({ ...updateParams, ...override })).toHaveProperty("error");
    expect(rpc).not.toHaveBeenCalled();
  });

  it.each(["部長", "副部長", "一般部員", "仮部員"])("refuses %s before the RPC", async (name) => {
    roleName = name;
    expect(await updateTransfer(updateParams)).toHaveProperty("error");
    expect(rpc).not.toHaveBeenCalled();
  });

  it.each([
    ["transfer_conflict", "55000", { error: "他の操作で更新されています。再読み込みしてください", errorKey: "transfer_conflict" }],
    ["transfer_inconsistent", "55000", { error: "他の操作で更新されています。再読み込みしてください", errorKey: "transfer_conflict" }],
    ["transfer_past_fiscal_year", "42501", { error: "過年度の資金移動を変更できるのは管理者のみです" }],
    ["No fiscal year covers the transfer date", "22023", { error: "取引日に対応する会計年度がありません" }],
    ["Transfer wallet must be active", "22023", { error: "有効な財布を選択してください" }],
    ["transfer_not_found", "P0002", { error: "対象のデータが見つかりません", errorKey: "transfer_not_found" }],
    ["Accounting system user not configured", "P0002", { error: "会計アカウントが設定されていません。管理者に連絡してください。" }],
    ["db down", "XX000", { error: "資金移動の更新に失敗しました" }],
  ])("maps the RPC error %s", async (message, code, expected) => {
    rpc.mockResolvedValue({ data: null, error: { message, code } });
    expect(await updateTransfer(updateParams)).toEqual(expected);
  });
});

describe("deleteTransfer (Issue #71)", () => {
  beforeEach(() => { roleName = "会計"; });

  it("calls delete_transfer with both legs' expected versions", async () => {
    rpc.mockResolvedValue({ data: 2, error: null });

    expect(await deleteTransfer(deleteParams)).toEqual({ success: true });
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("delete_transfer", {
      p_transfer_id: TRANSFER,
      p_expected_from_version: 2,
      p_expected_to_version: 3,
    });
  });

  it.each([
    ["bad id", { transferId: "nope" }],
    ["missing version", { expectedToVersion: 0 }],
  ])("rejects invalid input (%s) before the RPC", async (_label, override) => {
    expect(await deleteTransfer({ ...deleteParams, ...override })).toHaveProperty("error");
    expect(rpc).not.toHaveBeenCalled();
  });

  it.each(["部長", "副部長", "一般部員", "仮部員"])("refuses %s before the RPC", async (name) => {
    roleName = name;
    expect(await deleteTransfer(deleteParams)).toHaveProperty("error");
    expect(rpc).not.toHaveBeenCalled();
  });

  it.each([
    ["transfer_conflict", "55000", { error: "他の操作で更新されています。再読み込みしてください", errorKey: "transfer_conflict" }],
    ["transfer_past_fiscal_year", "42501", { error: "過年度の資金移動を変更できるのは管理者のみです" }],
    ["transfer_not_found", "P0002", { error: "対象のデータが見つかりません", errorKey: "transfer_not_found" }],
    ["Accounting system user not configured", "P0002", { error: "会計アカウントが設定されていません。管理者に連絡してください。" }],
    ["db down", "XX000", { error: "資金移動の削除に失敗しました" }],
  ])("maps the RPC error %s", async (message, code, expected) => {
    rpc.mockResolvedValue({ data: null, error: { message, code } });
    expect(await deleteTransfer(deleteParams)).toEqual(expected);
  });
});
