import { describe, expect, it, vi } from "vitest";
import { readLedgerTransactions } from "@/lib/ledger-data";
import { calculateLedgerTotals } from "@/lib/ledger";
import { buildRoleAccess } from "@/lib/roles/parse";
import type { AuthContext } from "@/lib/auth/types";
import { createSupabaseMock } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => "accounting-system" }));

const params = { accountingGroupId: "group", fyYear: 2026 };
const access = buildRoleAccess([]);
const lookups = {
  profiles: [{ id: "member", name: "Member" }],
  financialAccounts: [{ id: "wallet", name: "Cash" }],
};

describe("shared ledger reader", () => {
  it("loads receipt_received subsidies for the legacy virtual ledger", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") {
        return { data: { id: "group", type: "general" } };
      }
      if (call.table === "subsidy_items") {
        return {
          data: [{
            id: "subsidy",
            name: "Receipt received",
            requested_amount: 2000,
            approved_amount: 1500,
            actual_amount: 1200,
            created_at: "2026-10-01",
            applicant_id: "member",
            receipt_date: null,
            status: "receipt_received",
          }],
        };
      }
      return { data: [] };
    });
    const auth = { supabase: client } as unknown as AuthContext;

    const result = await readLedgerTransactions(auth, access, params, lookups);

    expect(result.data?.map((row) => row.id).sort()).toEqual([
      "subsidy-expense-subsidy",
      "subsidy-income-subsidy",
    ]);
    const subsidyQuery = calls.find((call) => call.table === "subsidy_items");
    expect(subsidyQuery?.filters).toContainEqual({
      method: "in",
      args: ["status", ["approved", "receipt_received", "receipt_submitted", "paid", "unexecuted"]],
    });
    expect(subsidyQuery?.filters).toContainEqual({
      method: "eq",
      args: ["ledger_mode", "legacy_virtual"],
    });
  });

  it("reuses SSR lookups while still querying the group before protected data", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return { data: { id: "group", type: "general" } };
      if (call.table === "transactions") return { data: [{
        id: "tx", created_by: "member", financial_account_id: "wallet", amount: -100,
        date: "2026-10-01", transaction_kind: "expense", approval_status: "pending",
      }] };
      if (call.table === "budgets") return { data: { amount: 200, carryover_amount: 50 } };
      return { data: [] };
    });
    const auth = { supabase: client } as unknown as AuthContext;
    const result = await readLedgerTransactions(auth, access, params, lookups);
    expect(result).not.toHaveProperty("error");
    if (!result.data) throw new Error("Expected ledger data");
    expect(result.data[0].created_by_name).toBe("Member");
    expect(result.data[0].financial_account_name).toBe("Cash");
    expect(result.budgetAmount).toBe(200);
    expect(result.carryoverAmount).toBe(50);
    expect(calls.map((c) => c.table)).toEqual([
      "accounting_groups", "transactions", "subsidy_items", "subsidy_item_links", "budgets",
    ]);
  });

  it.each(["restricted", "missing", "error"])("denies %s groups even with SSR lookups", async (kind) => {
    const { client, calls } = createSupabaseMock(() => ({
      data: kind === "missing" ? null : { id: "group", type: "club" },
      error: kind === "error" ? { message: "unavailable" } : null,
    }));
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);
      expect(result).toEqual({ error: "アクセス権限がありません" });
      expect(calls.map((c) => c.table)).toEqual(["accounting_groups"]);
    } finally {
      log.mockRestore();
    }
  });
});


it("resolves a soft-deleted member's name on subsequent ledger reads", async () => {
  const { client, calls } = createSupabaseMock((call) => {
    if (call.table === "accounting_groups") return { data: { id: "group", type: "general" } };
    if (call.table === "transactions") return { data: [{
      id: "tx", created_by: "deleted-member", financial_account_id: "wallet", amount: -100,
      date: "2026-10-01", transaction_kind: "expense", approval_status: "pending",
    }] };
    if (call.table === "profiles") return { data: [{ id: "deleted-member", name: "Former member", deleted_at: "2026-10-25" }] };
    return { data: [] };
  });
  const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params);
  expect(result.data?.[0].created_by_name).toBe("Former member");
  const profileQuery = calls.find((call) => call.table === "profiles");
  expect(profileQuery?.filters.some((filter) => filter.method === "is" && filter.args[0] === "deleted_at")).toBe(false);
});

describe("subsidy links in the shared ledger reader (Issue #90 PR4)", () => {
  const groupRow = { data: { id: "group", type: "general" } };
  const purchaseTx = {
    id: "tx-purchase", created_by: "member", financial_account_id: "wallet", amount: -12000,
    date: "2026-10-01", transaction_kind: "expense", approval_status: "approved",
  };
  const plainTx = {
    id: "tx-plain", created_by: "member", financial_account_id: "wallet", amount: -100, description: "Strings",
    date: "2026-09-01", transaction_kind: "expense", approval_status: "refunded",
  };
  const legacyItems = [
    {
      id: "legacy-approved", name: "Legacy", requested_amount: 2000, approved_amount: 1500,
      actual_amount: 1200, created_at: "2026-08-01", applicant_id: "member", receipt_date: null,
      status: "approved", ledger_mode: "legacy_virtual",
    },
    {
      id: "legacy-unexecuted", name: "Mic", requested_amount: 3000, approved_amount: 2000,
      actual_amount: 2198, created_at: "2026-07-01", applicant_id: "member", receipt_date: null,
      status: "unexecuted", ledger_mode: "legacy_virtual",
    },
  ];

  it("queries links with group and fiscal-year filters and attaches them as subsidy_link", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") return { data: [purchaseTx, plainTx] };
      if (call.table === "subsidy_item_links") {
        if (call.filters.some((filter) => filter.method === "is" && filter.args[0] === "transactions.deleted_at")) {
          return { data: [
            { subsidy_item_id: "x", allocated_amount: 12000, transactions: { approval_status: "approved", approved_by: "accountant", approved_at: "2026-10-08T00:00:00Z" } },
          ] };
        }
        return {
          data: [
            { transaction_id: "tx-purchase", role: "purchase", subsidy_item_id: "y", subsidy_items: { name: "Y", status: "approved" } },
            { transaction_id: "tx-purchase", role: "purchase", subsidy_item_id: "x", subsidy_items: { name: "X", status: "approved" } },
          ],
        };
      }
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    const linksQuery = calls.find((call) => call.table === "subsidy_item_links");
    expect(linksQuery?.filters).toContainEqual({ method: "eq", args: ["transactions.accounting_group_id", "group"] });
    expect(linksQuery?.filters).toContainEqual({ method: "eq", args: ["transactions.fiscal_year_id", 2026] });
    const purchase = result.data?.find((row) => row.id === "tx-purchase");
    expect(purchase?.subsidy_link).toEqual({
      role: "purchase",
      items: [
        { id: "x", name: "X", status: "approved", confirmed_allocation_total: "12000" },
        { id: "y", name: "Y", status: "approved", confirmed_allocation_total: "0" },
      ],
    });
    expect(result.data?.filter((row) => row.id === "tx-purchase")).toHaveLength(1);
    expect(result.data?.find((row) => row.id === "tx-plain")).not.toHaveProperty("subsidy_link");
  });

  it("adds the pending transaction's allocation to prior confirmed item purchases", async () => {
    const { client } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") return { data: [{ ...purchaseTx, approval_status: "pending" }] };
      if (call.table === "subsidy_item_links" && call.filters.some(
        (filter) => filter.method === "is" && filter.args[0] === "transactions.deleted_at",
      )) {
        return { data: [{
          subsidy_item_id: "item-a", allocated_amount: 5000,
          transactions: { approval_status: "approved", approved_by: "accountant", approved_at: "2026-10-08T00:00:00Z" },
        }] };
      }
      if (call.table === "subsidy_item_links") return { data: [{
        transaction_id: "tx-purchase", role: "purchase", subsidy_item_id: "item-a", allocated_amount: 3000,
        subsidy_items: { name: "Mic", status: "approved" },
      }] };
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    expect(result.data?.find((row) => row.id === "tx-purchase")?.subsidy_link?.items[0])
      .toMatchObject({ id: "item-a", confirmed_allocation_total: "8000" });
  });

  it("omits the fiscal-year link filter when no fiscal year is requested", async () => {
    const { client, calls } = createSupabaseMock((call) =>
      call.table === "accounting_groups" ? groupRow : { data: [] });

    await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, { accountingGroupId: "group" }, lookups);

    const linksQuery = calls.find((call) => call.table === "subsidy_item_links");
    expect(linksQuery?.filters.filter((filter) => filter.method === "eq")).toEqual([
      { method: "eq", args: ["transactions.accounting_group_id", "group"] },
    ]);
  });

  it("reads every page of links so a grant beyond the first page is never dropped", async () => {
    const fullPage = Array.from({ length: 1000 }, (_, index) => ({
      id: `link-${String(index).padStart(4, "0")}`,
      transaction_id: `tx-${index}`,
      role: "purchase",
      subsidy_item_id: "x",
      subsidy_items: { name: "X", status: "approved" },
    }));
    const grantTx = {
      id: "tx-grant", created_by: "member", financial_account_id: "wallet", amount: 6000,
      date: "2026-10-02", transaction_kind: "income", approval_status: "pending", description: "Grant",
    };
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") return { data: [grantTx] };
      if (call.table === "subsidy_item_links") {
        if (call.filters.some((filter) => filter.method === "is" && filter.args[0] === "transactions.deleted_at")) {
          return { data: [] };
        }
        const range = call.filters.find((filter) => filter.method === "range")?.args;
        if (range?.[0] === 0) return { data: fullPage };
        return {
          data: [{ id: "link-9999", transaction_id: "tx-grant", role: "grant", subsidy_item_id: "x", subsidy_items: { name: "X", status: "approved" } }],
        };
      }
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    const linkCalls = calls.filter((call) => call.table === "subsidy_item_links"
      && !call.filters.some((filter) => filter.method === "is" && filter.args[0] === "transactions.deleted_at"));
    expect(linkCalls.map((call) => call.filters.find((filter) => filter.method === "range")?.args)).toEqual([
      [0, 999], [1000, 1999],
    ]);
    expect(linkCalls[0].filters).toContainEqual({ method: "order", args: ["id", { ascending: true }] });
    expect(result.data?.find((row) => row.id === "tx-grant")?.subsidy_link?.role).toBe("grant");
  });

  it.each(["subsidy_items", "subsidy_item_links"])("fails closed when the %s query errors", async (table) => {
    const { client } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === table) return { data: null, error: { message: "unavailable" } };
      return { data: [] };
    });
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);
      expect(result).toEqual({ error: "データの取得に失敗しました" });
    } finally {
      log.mockRestore();
    }
  });

  it("flag-off parity: without links the rows equal the pre-PR4 output plus the 未執行 row", async () => {
    const { client } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") return { data: [plainTx] };
      if (call.table === "subsidy_items") return { data: legacyItems };
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    expect(result.data?.map((row) => [row.id, row.amount, row.description])).toEqual([
      ["tx-plain", -100, "Strings"],
      ["subsidy-expense-legacy-approved", -1200, "[支援金支出] Legacy"],
      ["subsidy-income-legacy-approved", 1500, "[支援金収入] Legacy"],
      ["subsidy-expense-legacy-unexecuted", -2198, "[未執行] Mic"],
    ]);
    expect(result.data?.some((row) => "subsidy_link" in row)).toBe(false);
  });
});

describe("club-wide wallet balances in the shared ledger reader (Issue #67)", () => {
  const accountingAccess = buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]);
  const clubGroup = { data: { id: "group", type: "club" } };
  const balances = [
    { id: "cash", name: "金庫", is_active: true, balance: 12000 },
    { id: "old", name: "旧口座", is_active: false, balance: 500 },
  ];

  it("reads balances through get_wallet_balances with the selected fiscal year for the club group", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return clubGroup;
      if (call.table === "get_wallet_balances") return { data: balances };
      return { data: [] };
    });

    const result = await readLedgerTransactions(
      { supabase: client } as unknown as AuthContext, accountingAccess, params, lookups,
    );

    expect(result).not.toHaveProperty("error");
    expect(result.walletBalances).toEqual(balances);
    const rpcCalls = calls.filter((call) => call.op === "rpc");
    expect(rpcCalls).toEqual([
      { table: "get_wallet_balances", op: "rpc", payload: { p_fiscal_year_id: 2026 }, filters: [] },
    ]);
  });

  it("omits the cut-off argument when no fiscal year is selected", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return clubGroup;
      if (call.table === "get_wallet_balances") return { data: balances };
      return { data: [] };
    });

    await readLedgerTransactions(
      { supabase: client } as unknown as AuthContext, accountingAccess, { accountingGroupId: "group" }, lookups,
    );

    expect(calls.find((call) => call.op === "rpc")?.payload).toEqual({});
  });

  it("returns null balances instead of zeros when the RPC fails, without failing the ledger", async () => {
    const consoleError = vi.spyOn(console, "error").mockImplementation(() => {});
    const { client } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return clubGroup;
      if (call.table === "get_wallet_balances") return { error: { code: "42501", message: "denied" } };
      return { data: [] };
    });

    const result = await readLedgerTransactions(
      { supabase: client } as unknown as AuthContext, accountingAccess, params, lookups,
    );

    expect(result).not.toHaveProperty("error");
    expect(result.walletBalances).toBeNull();
    consoleError.mockRestore();
  });

  it("does not read balances for a non-club group", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return { data: { id: "group", type: "general" } };
      return { data: [] };
    });

    const result = await readLedgerTransactions(
      { supabase: client } as unknown as AuthContext, accountingAccess, params, lookups,
    );

    expect(result.walletBalances).toBeUndefined();
    expect(calls.some((call) => call.op === "rpc")).toBe(false);
  });

  it("denies the club group to a non-viewer before any balance read", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return clubGroup;
      return { data: [] };
    });

    const result = await readLedgerTransactions(
      { supabase: client } as unknown as AuthContext, access, params, lookups,
    );

    expect(result).toEqual({ error: "アクセス権限がありません" });
    expect(calls.some((call) => call.op === "rpc")).toBe(false);
  });
});

describe("paged transaction read in the shared ledger reader (Issue #78)", () => {
  const groupRow = { data: { id: "group", type: "general" } };
  const rangeOf = (call: { filters: Array<{ method: string; args: unknown[] }> }) =>
    call.filters.find((filter) => filter.method === "range")?.args;
  const makeRows = (count: number, offset: number) =>
    Array.from({ length: count }, (_, index) => {
      const n = offset + index;
      return {
        id: `tx-${String(n).padStart(5, "0")}`,
        created_by: "member",
        financial_account_id: "wallet",
        // Alternate income and expense so both totals are exercised.
        amount: n % 2 === 0 ? 300 : -100,
        date: "2026-10-01",
        transaction_kind: n % 2 === 0 ? "income" : "expense",
        approval_status: "approved",
      };
    });
  const txCalls = (calls: Array<{ table: string; filters: Array<{ method: string; args: unknown[] }> }>) =>
    calls.filter((call) => call.table === "transactions");

  it("returns every row across pages so the totals match the sum over all rows", async () => {
    const rest = 234;
    const { client } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") {
        return { data: rangeOf(call)?.[0] === 0 ? makeRows(1000, 0) : makeRows(rest, 1000) };
      }
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    if (!result.data) throw new Error("Expected ledger data");
    expect(result.data).toHaveLength(1000 + rest);
    expect(new Set(result.data.map((row) => row.id)).size).toBe(1000 + rest);
    const all = [...makeRows(1000, 0), ...makeRows(rest, 1000)];
    const expectedIncome = all.filter((row) => row.amount > 0).reduce((sum, row) => sum + row.amount, 0);
    const expectedExpense = all.filter((row) => row.amount < 0).reduce((sum, row) => sum - row.amount, 0);
    const totals = calculateLedgerTotals(result.data, 0, 0);
    expect(totals.income).toBe(expectedIncome);
    expect(totals.expense).toBe(expectedExpense);
    expect(totals.budgetRemaining).toBe(expectedIncome - expectedExpense);
  });

  it("pages with range(0,999) then range(1000,1999) ordered by date desc then id", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") {
        return { data: rangeOf(call)?.[0] === 0 ? makeRows(1000, 0) : makeRows(5, 1000) };
      }
      return { data: [] };
    });

    await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    const pages = txCalls(calls);
    expect(pages.map(rangeOf)).toEqual([[0, 999], [1000, 1999]]);
    for (const page of pages) {
      const orders = page.filters.filter((filter) => filter.method === "order");
      expect(orders.map((filter) => filter.args)).toEqual([
        ["date", { ascending: false }],
        ["id", { ascending: true }],
      ]);
      expect(page.filters).toContainEqual({ method: "eq", args: ["accounting_group_id", "group"] });
      expect(page.filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
      expect(page.filters).toContainEqual({ method: "eq", args: ["fiscal_year_id", 2026] });
    }
  });

  it("fails closed without partial data when the second page errors", async () => {
    const { client } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") {
        return rangeOf(call)?.[0] === 0
          ? { data: makeRows(1000, 0) }
          : { data: null, error: { message: "unavailable" } };
      }
      return { data: [] };
    });
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);
      expect(result).toEqual({ error: "データの取得に失敗しました" });
    } finally {
      log.mockRestore();
    }
  });

  it("terminates after an empty page when exactly 1000 rows exist", async () => {
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "transactions") {
        return { data: rangeOf(call)?.[0] === 0 ? makeRows(1000, 0) : [] };
      }
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    expect(result.data).toHaveLength(1000);
    expect(txCalls(calls).map(rangeOf)).toEqual([[0, 999], [1000, 1999]]);
  });

  it("omits the fiscal-year filter when no fiscal year is requested", async () => {
    const { client, calls } = createSupabaseMock((call) =>
      call.table === "accounting_groups" ? groupRow : { data: [] });

    await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, { accountingGroupId: "group" }, lookups);

    expect(txCalls(calls)[0].filters.some((filter) => filter.args[0] === "fiscal_year_id")).toBe(false);
  });

  it("pages legacy subsidy items and keeps them all", async () => {
    const item = (n: number) => ({
      id: `item-${String(n).padStart(4, "0")}`, name: `Item ${n}`, requested_amount: 1000,
      approved_amount: 1000, actual_amount: 1000, created_at: "2026-08-01", applicant_id: "member",
      receipt_date: null, status: "approved", ledger_mode: "legacy_virtual",
    });
    const { client, calls } = createSupabaseMock((call) => {
      if (call.table === "accounting_groups") return groupRow;
      if (call.table === "subsidy_items") {
        return { data: rangeOf(call)?.[0] === 0 ? Array.from({ length: 1000 }, (_, i) => item(i)) : [item(1000)] };
      }
      return { data: [] };
    });

    const result = await readLedgerTransactions({ supabase: client } as unknown as AuthContext, access, params, lookups);

    const pages = calls.filter((call) => call.table === "subsidy_items");
    expect(pages.map(rangeOf)).toEqual([[0, 999], [1000, 1999]]);
    expect(pages[0].filters).toContainEqual({ method: "order", args: ["id", { ascending: true }] });
    // Each approved legacy item synthesizes an expense and an income row.
    expect(result.data).toHaveLength(1001 * 2);
  });
});
