import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { createSupabaseMock, hasFilter } from "../helpers/supabase-mock";

const ME = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
type TestRole = { name: string; type: string };
const ACCOUNTING: TestRole = { name: "会計", type: "accounting" };
let role: TestRole = ACCOUNTING;
let currentYear: number | null = 2026;
let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client, profileId: ME }),
  getCurrentRoles: async () => buildRoleAccess([{ ...role, accountingGroupId: null }]),
}));
vi.mock("@/lib/cache", () => ({
  getAccountingGroups: async () => [{ id: "g1", name: "Team One", type: "team", is_active: true }],
}));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => "accounting-system" }));
vi.mock("@/app/actions", () => ({ updateTransactionStatus: vi.fn() }));
vi.mock("@/components/mobile-new-transaction-fab", () => ({ MobileNewTransactionFab: () => null }));
vi.mock("next/navigation", () => ({
  redirect: vi.fn(),
  useRouter: () => ({ refresh: vi.fn() }),
}));
const { default: Home } = await import("@/app/(authenticated)/page");

beforeEach(() => {
  role = ACCOUNTING;
  currentYear = 2026;
  db = createSupabaseMock((call) => {
    const isQueue = call.table === "transactions" && hasFilter(call, "eq", "approval_status");
    if (call.table === "fiscal_years") {
      // `.eq("is_current", true)` is the current-year lookup; otherwise the latest-year fallback.
      return hasFilter(call, "eq", "is_current")
        ? { data: currentYear === null ? null : { year: currentYear } }
        : { data: [{ year: 2025 }] };
    }
    if (call.table === "financial_accounts") {
      return { data: [{ id: "w1", name: "現金", type: "cash", is_active: true, display_order: 1 }] };
    }
    if (isQueue) {
      return {
        count: 1,
        data: [{
          id: "t1", date: "2026-05-01", created_at: "2026-05-02T00:00:00Z", amount: -1200,
          description: "Queue snack", accounting_group_id: "g1", fiscal_year_id: 2026,
          created_by: OTHER, financial_account_id: "w1",
        }],
      };
    }
    if (call.table === "profiles") return { data: [{ id: OTHER, name: "Sato" }] };
    if (call.table === "subsidy_items" && hasFilter(call, "eq", "status")) return { count: 3 };
    return { data: [] };
  });
});

const render = async () => renderToStaticMarkup(await Home());

describe("home approval queue", () => {
  it.each([
    ["会計", ACCOUNTING],
    ["admin", { name: "Local Admin", type: "admin" }],
  ])("shows the queue and the subsidy summary to %s", async (_label, approverRole) => {
    role = approverRole;
    const html = await render();
    expect(html).toContain("承認待ちの申請");
    expect(html).toContain("Queue snack");
    expect(html).toContain("Team One");
    expect(html).toContain("Sato");
    expect(html).toContain("受付待ちの支援金申請");
    expect(html).toContain("3件");
  });

  it("links the group name to that group's ledger in the row's fiscal year", async () => {
    const html = await render();
    expect(html).toContain('href="/ledger?group=g1&amp;year=2026"');
  });

  it.each([
    ["部員", { name: "general", type: "general" }],
    ["部長", { name: "部長", type: "general" }],
    ["仮部員 (Tier 7)", { name: "仮部員", type: "general" }],
  ])("hides the queue and skips its queries for %s", async (_label, otherRole) => {
    role = otherRole;
    const html = await render();
    expect(html).not.toContain("承認待ちの申請");
    expect(html).not.toContain("受付待ちの支援金申請");
    expect(html).toContain("あなたの申請状況");
    const queueCalls = db.calls.filter(
      (c) =>
        (c.table === "transactions" && hasFilter(c, "eq", "approval_status")) ||
        c.table === "subsidy_item_links" ||
        (c.table === "subsidy_items" && hasFilter(c, "eq", "status")),
    );
    expect(queueCalls).toHaveLength(0);
  });

  const queueQueries = () =>
    db.calls.filter(
      (c) =>
        (c.table === "transactions" && hasFilter(c, "eq", "approval_status")) ||
        (c.table === "subsidy_items" && hasFilter(c, "eq", "status")),
    );

  it("gives 会計 an empty queue without querying when no year is current, ignoring the latest-year fallback", async () => {
    currentYear = null;
    const html = await render();
    expect(html).toContain("承認待ちの申請はありません");
    expect(html).not.toContain("Queue snack");
    expect(queueQueries()).toHaveLength(0);
  });

  it("keeps showing the queue to admin when no year is current", async () => {
    role = { name: "Local Admin", type: "admin" };
    currentYear = null;
    const html = await render();
    expect(html).toContain("Queue snack");
    expect(queueQueries().length).toBeGreaterThan(0);
  });
});
