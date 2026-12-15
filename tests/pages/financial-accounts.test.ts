import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { formatCurrency } from "@/lib/format";
import { createSupabaseMock, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

let role: string;
let tier7: boolean;
let walletsResult: QueryResult;
let balancesResult: QueryResult;
let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => "accounting-system" }));
vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client }),
  getCurrentRoles: async () => ({
    ...buildRoleAccess([{ name: role, type: role === "admin" ? "admin" : "general", accountingGroupId: null }]),
    isTier7: tier7,
  }),
}));
const redirect = vi.fn((path: string) => {
  throw new Error(`redirect:${path}`);
});
vi.mock("next/navigation", () => ({ redirect, useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/report-error", () => ({ reportError: vi.fn(), captureError: vi.fn() }));
const { default: FinancialAccountsPage } = await import("@/app/(authenticated)/admin/financial-accounts/page");

const CASH_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const CASH_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const BANK = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";

function wallet(overrides: Record<string, unknown>) {
  return { id: CASH_A, name: "金庫", type: "cash", is_active: true, display_order: 10, ...overrides };
}

beforeEach(() => {
  role = "admin";
  tier7 = false;
  redirect.mockClear();
  walletsResult = {
    data: [
      wallet({}),
      wallet({ id: BANK, name: "銀行口座", type: "bank", display_order: 20 }),
      wallet({ id: CASH_B, name: "予備金庫", display_order: 30, is_active: false }),
    ],
  };
  balancesResult = {
    data: [
      { id: CASH_A, name: "金庫", is_active: true, balance: 0 },
      { id: BANK, name: "銀行口座", is_active: true, balance: 12_000 },
      { id: CASH_B, name: "予備金庫", is_active: false, balance: 0 },
    ],
  };
  db = createSupabaseMock((call: QueryCall) => (call.op === "rpc" ? balancesResult : walletsResult));
});

async function render(): Promise<string> {
  return renderToStaticMarkup(await FinancialAccountsPage());
}

describe("financial accounts page", () => {
  it.each(["member", "会計", "部長", "副部長"])("denies %s before reading anything", async (who) => {
    role = who;

    expect(await render()).toContain("アクセス権限がありません");
    expect(db.calls).toHaveLength(0);
  });

  it("redirects a restricted (Tier 7) user home", async () => {
    tier7 = true;

    await expect(render()).rejects.toThrow("redirect:/");
    expect(db.calls).toHaveLength(0);
  });

  it("lists wallets in display order with type, status and balance", async () => {
    const html = await render();

    const read = db.calls.find((call) => call.table === "financial_accounts");
    expect(read?.filters.filter((f) => f.method === "order").map((f) => f.args)).toEqual([
      ["display_order", { ascending: true }],
      ["id", { ascending: true }],
    ]);
    expect(db.calls.find((call) => call.op === "rpc")?.payload).toEqual({});
    expect(html.indexOf("銀行口座")).toBeLessThan(html.indexOf("予備金庫"));
    expect(html).toContain("有効");
    expect(html).toContain("停止中");
    expect(html).toContain(formatCurrency(12_000));
  });

  it("marks only the default cash wallet", async () => {
    const html = await render();

    expect(html.match(/既定の金庫/g)).toHaveLength(2);
    // The badge row holds one match and the explanation list holds the other.
    expect(html).toContain('ml-2">既定の金庫</span>');
    expect(html.match(/ml-2">既定の金庫</g)).toHaveLength(1);
  });

  it("explains the zero-balance, last-cash and append-at-end rules", async () => {
    const html = await render();

    expect(html).toContain("残高が 0 円の財布だけ");
    expect(html).toContain("最後の有効な金庫は停止できません");
    expect(html).toContain("並び順の最後");
  });

  it("disables stopping a wallet that has a balance and says why", async () => {
    const html = await render();

    expect(html).toContain("残高が 0 円ではないため、停止できません");
    expect(html).toContain('aria-label="銀行口座 を停止"');
    expect(html).toContain("disabled");
  });

  it("disables stopping the last active cash wallet and says why", async () => {
    const html = await render();

    expect(html).toContain("有効な金庫が 1 つもなくなるため、停止できません");
  });

  it("offers resume for a stopped wallet and rename for every wallet", async () => {
    const html = await render();

    expect(html).toContain('aria-label="予備金庫 を再開"');
    expect(html.match(/の名前を変更/g)).toHaveLength(3);
  });

  it("shows an empty state without wallets", async () => {
    walletsResult = { data: [] };

    expect(await render()).toContain("財布がありません");
  });

  it("shows an error state when the wallets cannot be read", async () => {
    walletsResult = { data: null, error: { message: "unavailable" } };

    const html = await render();

    expect(html).toContain("財布の一覧を取得できませんでした");
    expect(db.calls.some((call) => call.op === "rpc")).toBe(false);
  });

  it("still lists wallets without balances when the balance call fails", async () => {
    balancesResult = { data: null, error: { code: "XX000", message: "boom" } };

    const html = await render();

    expect(html).toContain("残高を取得できませんでした");
    expect(html).toContain("銀行口座");
    expect(html).not.toContain(formatCurrency(12_000));
    // With the balance unknown the app does not claim the stop will fail.
    expect(html).not.toContain("残高が 0 円ではないため、停止できません。先に資金移動");
  });
});
