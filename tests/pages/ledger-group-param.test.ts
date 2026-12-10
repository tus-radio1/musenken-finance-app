import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { createSupabaseMock } from "../helpers/supabase-mock";

type Group = { id: string; name: string; type: string | null; is_active: boolean };
const GROUPS: Group[] = [
  { id: "g-open", name: "Open", type: "general", is_active: true },
  { id: "g-team", name: "Team", type: "team", is_active: true },
  { id: "g-other", name: "Other", type: "team", is_active: true },
];
const FISCAL_YEARS = [
  { year: 2026, is_current: true },
  { year: 2025, is_current: false },
];

let role = { name: "Local Admin", type: "admin" };
let budgetGroupIds: string[] = [];
let db: ReturnType<typeof createSupabaseMock>;
const readLedgerTransactions = vi.fn();
let viewProps: Record<string, unknown> | null = null;

vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client, user: { id: "me" } }),
  getCurrentRoles: async () => buildRoleAccess([{ ...role, accountingGroupId: null }]),
}));
vi.mock("@/lib/cache", () => ({
  getAccountingGroups: async () => GROUPS,
  getFiscalYears: async () => FISCAL_YEARS,
}));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => "accounting" }));
vi.mock("@/lib/ledger-data", () => ({
  readLedgerTransactions: (...args: unknown[]) => readLedgerTransactions(...args),
}));
vi.mock("@/components/ledger-view", () => ({
  default: (props: Record<string, unknown>) => {
    viewProps = props;
    return null;
  },
}));
vi.mock("@/components/layout/page-shell", () => ({
  PageShell: ({ children }: { children: unknown }) => children,
}));
const { default: LedgerPage } = await import("@/app/(authenticated)/ledger/page");

beforeEach(() => {
  role = { name: "Local Admin", type: "admin" };
  budgetGroupIds = [];
  viewProps = null;
  readLedgerTransactions.mockReset();
  readLedgerTransactions.mockResolvedValue({ data: [], budgetAmount: 0, carryoverAmount: 0 });
  db = createSupabaseMock((call) => {
    if (call.table === "budgets") {
      return { data: budgetGroupIds.map((id) => ({ accounting_group_id: id })) };
    }
    return { data: [] };
  });
});

async function open(params: { year?: string; group?: string | string[] }) {
  // The page returns a React element; the mocked view records its props when rendered.
  const element = await LedgerPage({ searchParams: Promise.resolve(params) });
  const shell = element as { props: { children: { type: (props: unknown) => unknown; props: unknown } } };
  const view = shell.props.children;
  view.type(view.props);
  return { teams: (viewProps?.teams ?? []) as { id: string }[] };
}

const requestedGroup = () =>
  (readLedgerTransactions.mock.calls[0]?.[2] as { accountingGroupId: string } | undefined)
    ?.accountingGroupId;

describe("/ledger?group= on the server", () => {
  it("loads the requested group when the viewer may see it", async () => {
    await open({ group: "g-team" });
    expect(requestedGroup()).toBe("g-team");
  });

  it("tags the initial data with its group and fiscal year", async () => {
    await open({ group: "g-team" });
    expect(viewProps?.initialData).toMatchObject({ groupId: "g-team", fyYear: 2026 });
  });

  it("falls back to the default group when no group is requested", async () => {
    await open({});
    expect(requestedGroup()).toBe(GROUPS[0].id);
  });

  it.each([
    ["an unknown id", "does-not-exist"],
    ["a malformed id", "'; drop table groups; --"],
    ["an empty id", ""],
  ])("falls back to the default group for %s without an error", async (_label, group) => {
    await open({ group });
    expect(requestedGroup()).toBe("g-open");
    expect(readLedgerTransactions).toHaveBeenCalledTimes(1);
  });

  it("uses the first value of a repeated parameter", async () => {
    await open({ group: ["g-other", "g-team"] });
    expect(requestedGroup()).toBe("g-other");
  });

  it("falls back for a group the viewer may not see", async () => {
    role = { name: "general", type: "general" };
    const { teams } = await open({ group: "g-team" });
    expect(teams.map((team) => team.id)).toEqual(["g-open"]);
    expect(requestedGroup()).toBe("g-open");
  });

  it("falls back when the group has no budget in the selected past year", async () => {
    budgetGroupIds = ["g-other"];
    const { teams } = await open({ year: "2025", group: "g-team" });
    expect(teams.map((team) => team.id)).toEqual(["g-other"]);
    expect(requestedGroup()).toBe("g-other");
  });

  it("keeps the requested group in a past year when it had a budget", async () => {
    budgetGroupIds = ["g-other", "g-team"];
    await open({ year: "2025", group: "g-team" });
    expect(requestedGroup()).toBe("g-team");
  });
});
