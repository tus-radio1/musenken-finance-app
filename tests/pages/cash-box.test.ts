import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { formatCurrency } from "@/lib/format";
import { createSupabaseMock, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

let role: string;
let countsResult: QueryResult;
let balancesResult: QueryResult;
let db: ReturnType<typeof createSupabaseMock>;

vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client }),
  getCurrentRoles: async () =>
    buildRoleAccess([{ name: role, type: role === "admin" ? "admin" : "general", accountingGroupId: null }]),
}));
vi.mock("next/navigation", () => ({ redirect: vi.fn(), useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/report-error", () => ({ reportError: vi.fn(), captureError: vi.fn() }));
const { default: CashBoxPage } = await import("@/app/(authenticated)/cash-box/page");

const ZERO_YEN = {
  yen_10000: 0, yen_5000: 0, yen_2000: 0, yen_1000: 0, yen_500: 0,
  yen_100: 0, yen_50: 0, yen_10: 0, yen_5: 0, yen_1: 0,
};

function row(overrides: Record<string, unknown>) {
  return {
    id: "c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2",
    counted_on: "2026-12-14",
    ...ZERO_YEN,
    foreign_items: [],
    note: null,
    created_by: "11111111-1111-4111-8111-111111111111",
    created_at: "2026-12-14T03:00:00Z",
    updated_by: null,
    updated_at: "2026-12-14T03:00:00Z",
    ...overrides,
  };
}

beforeEach(() => {
  role = "会計";
  countsResult = { data: [] };
  balancesResult = { data: [] };
  db = createSupabaseMock((call: QueryCall) =>
    call.op === "rpc" ? balancesResult : countsResult);
});

async function render(): Promise<string> {
  return renderToStaticMarkup(await CashBoxPage());
}

describe("cash box page", () => {
  it.each(["member", "部長", "副部長"])("denies %s before reading anything", async (who) => {
    role = who;

    const html = await render();

    expect(html).toContain("アクセス権限がありません");
    expect(db.calls).toHaveLength(0);
  });

  it.each(["会計", "admin"])("lets %s see the page", async (who) => {
    role = who;

    expect(await render()).not.toContain("アクセス権限がありません");
  });

  it("shows an empty state without records and skips the balance call", async () => {
    const html = await render();

    expect(html).toContain("まだ記録がありません");
    expect(db.calls.some((call) => call.op === "rpc")).toBe(false);
  });

  it("reads records newest first", async () => {
    await render();

    const read = db.calls.find((call) => call.table === "cash_counts");
    expect(read?.filters.filter((f) => f.method === "order").map((f) => f.args)).toEqual([
      ["counted_on", { ascending: false }],
      ["created_at", { ascending: false }],
    ]);
  });

  it("shows totals, the ledger balance and a signed difference for each record", async () => {
    countsResult = {
      data: [
        row({
          id: "a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1",
          counted_on: "2026-12-14",
          yen_10000: 2,
          yen_500: 1,
          foreign_items: [
            { currency: "USD", denomination: 0.25, quantity: 50 },
            { currency: "USD", denomination: 1, quantity: 3 },
          ],
          note: "<b>備考</b>",
        }),
        row({ id: "b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2", counted_on: "2026-11-30", yen_1000: 5 }),
      ],
    };
    balancesResult = {
      data: [
        { as_of: "2026-12-14", balance: 20_000 },
        { as_of: "2026-11-30", balance: 5_000 },
      ],
    };

    const html = await render();

    const rpc = db.calls.find((call) => call.op === "rpc");
    expect(rpc?.table).toBe("get_cash_balances_as_of");
    expect(rpc?.payload).toEqual({ p_dates: ["2026-12-14", "2026-11-30"] });
    expect(html).toContain(formatCurrency(20_500));
    expect(html).toContain("台帳の金庫残高（2026-12-14 時点）");
    expect(html).toContain(`実物が ${formatCurrency(500)} 多い`);
    expect(html).toContain("一致");
    // Foreign rows stay out of the JPY total and are grouped with a currency total.
    expect(html).toContain("USD 15.50");
    expect(html).toContain("米ドル");
    // The note is escaped, not rendered as HTML.
    expect(html).toContain("&lt;b&gt;備考&lt;/b&gt;");
    expect(html).not.toContain("<b>備考</b>");
  });

  it("says the physical cash is less when the count is below the ledger", async () => {
    countsResult = { data: [row({ yen_1000: 2 })] };
    balancesResult = { data: [{ as_of: "2026-12-14", balance: 5_000 }] };

    expect(await render()).toContain(`実物が ${formatCurrency(3_000)} 少ない`);
  });

  it("still lists the counts when the balance call fails", async () => {
    countsResult = { data: [row({ yen_1000: 2 })] };
    balancesResult = { data: null, error: { code: "XX000", message: "boom" } };

    const html = await render();

    expect(html).toContain("取得できませんでした");
    expect(html).toContain(formatCurrency(2_000));
    expect(html).not.toContain("実物が");
  });

  it("shows an error state when the counts cannot be read", async () => {
    countsResult = { data: null, error: { message: "unavailable" } };

    const html = await render();

    expect(html).toContain("金庫の枚数を取得できませんでした");
    expect(db.calls.some((call) => call.op === "rpc")).toBe(false);
  });
});
