import { describe, expect, it, vi } from "vitest";
import {
  readApprovalQueue,
  readPendingSubsidyCount,
} from "@/lib/approval-queue-data";
import { QUEUE_LIMIT } from "@/lib/approval-queue";
import { buildRoleAccess } from "@/lib/roles/parse";
import type { SupabaseServerClient } from "@/lib/auth/types";
import { createSupabaseMock, hasFilter, type QueryCall } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => "accounting-system" }));

const ME = "me";
const FY = 2026;
const admin = buildRoleAccess([{ name: "Local Admin", type: "admin", accountingGroupId: null }]);
const accounting = buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]);
const groups = [
  { id: "g-team", name: "Team", type: "team" },
  { id: "g-club", name: "Club", type: "club" },
];

const tx = (overrides: Record<string, unknown>) => ({
  id: "t1",
  date: "2026-05-01",
  created_at: "2026-05-02T00:00:00Z",
  amount: -1200,
  description: "Snacks",
  accounting_group_id: "g-team",
  fiscal_year_id: FY,
  created_by: "member-1",
  financial_account_id: "w1",
  ...overrides,
});

type Handlers = {
  transactions?: { data?: unknown; error?: unknown; count?: number | null };
  links?: { data?: unknown; error?: unknown };
  profiles?: { data?: unknown; error?: unknown };
};

function setup(handlers: Handlers) {
  const { client, calls } = createSupabaseMock((call: QueryCall) => {
    if (call.table === "transactions") return handlers.transactions ?? { data: [], count: 0 };
    if (call.table === "subsidy_item_links") return handlers.links ?? { data: [] };
    if (call.table === "profiles") return handlers.profiles ?? { data: [] };
    return { data: [] };
  });
  return { supabase: client as unknown as SupabaseServerClient, calls };
}

const run = (supabase: SupabaseServerClient, access = admin) =>
  readApprovalQueue({ supabase, profileId: ME, access, currentFiscalYear: FY, groups });

describe("readApprovalQueue", () => {
  it("queries pending, non-deleted, non-transfer rows of other people, oldest first, capped", async () => {
    const { supabase, calls } = setup({ transactions: { data: [], count: 0 } });
    await run(supabase);
    const call = calls[0];
    expect(call.table).toBe("transactions");
    expect(call.filters).toContainEqual({ method: "eq", args: ["approval_status", "pending"] });
    expect(call.filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
    expect(call.filters).toContainEqual({ method: "neq", args: ["transaction_kind", "transfer"] });
    expect(call.filters).toContainEqual({
      method: "or",
      args: [`created_by.is.null,created_by.neq.${ME}`],
    });
    expect(hasFilter(call, "neq", "created_by")).toBe(false);
    expect(call.filters).toContainEqual({ method: "order", args: ["created_at", { ascending: true }] });
    expect(call.filters).toContainEqual({ method: "limit", args: [QUEUE_LIMIT] });
  });

  it("does not filter by fiscal year for admin", async () => {
    const { supabase, calls } = setup({});
    await run(supabase, admin);
    expect(hasFilter(calls[0], "eq", "fiscal_year_id")).toBe(false);
  });

  it("restricts 会計 to the current fiscal year", async () => {
    const { supabase, calls } = setup({});
    await run(supabase, accounting);
    expect(calls[0].filters).toContainEqual({ method: "eq", args: ["fiscal_year_id", FY] });
  });

  it("returns an empty queue for 会計 without a current year, without querying", async () => {
    const { supabase, calls } = setup({});
    const result = await readApprovalQueue({
      supabase, profileId: ME, access: accounting, currentFiscalYear: undefined, groups,
    });
    expect(result.rows).toEqual([]);
    expect(calls).toHaveLength(0);
  });

  it("maps rows with group, applicant name and the 会計 override", async () => {
    const { supabase } = setup({
      transactions: {
        data: [
          tx({ id: "t1" }),
          tx({ id: "t2", created_by: "accounting-system", accounting_group_id: "g-club" }),
        ],
        count: 2,
      },
      profiles: { data: [{ id: "member-1", name: "Sato" }] },
    });
    const result = await run(supabase);
    expect(result.totalCount).toBe(2);
    expect(result.rows[0]).toMatchObject({
      id: "t1", groupName: "Team", creatorName: "Sato", amount: -1200, mode: "inline", fiscalYear: FY,
    });
    expect(result.rows[1]).toMatchObject({ groupName: "Club", creatorName: "会計" });
  });

  it("keeps a row whose creator is NULL, which the server can still decide", async () => {
    const { supabase, calls } = setup({
      transactions: { data: [tx({ id: "t-null", created_by: null })], count: 1 },
    });
    const result = await run(supabase);
    expect(result.rows).toHaveLength(1);
    expect(result.rows[0]).toMatchObject({ id: "t-null", creatorId: null, creatorName: "不明", mode: "inline" });
    expect(result.totalCount).toBe(1);
    expect(calls.filter((c) => c.table === "profiles")).toHaveLength(0);
  });

  it("does not look up the 会計 system user as a profile", async () => {
    const { supabase, calls } = setup({
      transactions: { data: [tx({ created_by: "accounting-system" })], count: 1 },
    });
    await run(supabase);
    expect(calls.filter((c) => c.table === "profiles")).toHaveLength(0);
  });

  it("marks subsidy-linked rows for the ledger", async () => {
    const { supabase, calls } = setup({
      transactions: { data: [tx({ id: "t1" }), tx({ id: "t2" })], count: 2 },
      links: { data: [{ transaction_id: "t2", role: "purchase" }] },
    });
    const result = await run(supabase);
    expect(result.rows.map((r) => r.mode)).toEqual(["inline", "ledger"]);
    const linkCall = calls.find((c) => c.table === "subsidy_item_links");
    expect(linkCall?.filters).toContainEqual({ method: "in", args: ["transaction_id", ["t1", "t2"]] });
    expect(linkCall?.filters).toContainEqual({ method: "in", args: ["role", ["purchase", "grant"]] });
  });

  it("fails closed when the link read fails: no inline actions", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const { supabase } = setup({
        transactions: { data: [tx({ id: "t1" })], count: 1 },
        links: { error: { message: "down" } },
      });
      const result = await run(supabase);
      expect(result.linkError).toBe(true);
      expect(result.rows.map((r) => r.mode)).toEqual(["none"]);
    } finally {
      log.mockRestore();
    }
  });

  it("keeps rows with an unknown applicant name when the profile read fails", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const { supabase } = setup({
        transactions: { data: [tx({ id: "t1" })], count: 1 },
        profiles: { error: { message: "down" } },
      });
      const result = await run(supabase);
      expect(result.rows[0].creatorName).toBe("不明");
      expect(result.rows[0].mode).toBe("inline");
    } finally {
      log.mockRestore();
    }
  });

  it("reports a load error instead of rows when the main query fails", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const { supabase } = setup({ transactions: { error: { message: "down" } } });
      const result = await run(supabase);
      expect(result).toMatchObject({ loadError: true, rows: [], totalCount: 0 });
    } finally {
      log.mockRestore();
    }
  });

  it("keeps the exact total beyond the cap", async () => {
    const { supabase } = setup({
      transactions: { data: [tx({ id: "t1" })], count: QUEUE_LIMIT + 35 },
    });
    const result = await run(supabase);
    expect(result.rows).toHaveLength(1);
    expect(result.totalCount).toBe(QUEUE_LIMIT + 35);
  });

  it("lets 会計 not decide a past-year row that slips through", async () => {
    const { supabase } = setup({
      transactions: { data: [tx({ fiscal_year_id: FY - 1 })], count: 1 },
    });
    const result = await run(supabase, accounting);
    expect(result.rows[0].mode).toBe("none");
  });
});

describe("readPendingSubsidyCount", () => {
  it("counts pending, non-deleted items for admin across years", async () => {
    const { client } = createSupabaseMock(() => ({ count: 4 }));
    const count = await readPendingSubsidyCount(client as unknown as SupabaseServerClient, admin, FY);
    expect(count).toBe(4);
  });

  it("applies the same filters and scopes 会計 to the current year", async () => {
    const { client, calls } = createSupabaseMock(() => ({ count: 2 }));
    const count = await readPendingSubsidyCount(client as unknown as SupabaseServerClient, accounting, FY);
    expect(count).toBe(2);
    expect(calls[0].table).toBe("subsidy_items");
    expect(calls[0].filters).toContainEqual({ method: "eq", args: ["status", "pending"] });
    expect(calls[0].filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
    expect(calls[0].filters).toContainEqual({ method: "eq", args: ["fiscal_year_id", FY] });
  });

  it("does not scope admin by year", async () => {
    const { client, calls } = createSupabaseMock(() => ({ count: 1 }));
    await readPendingSubsidyCount(client as unknown as SupabaseServerClient, admin, FY);
    expect(hasFilter(calls[0], "eq", "fiscal_year_id")).toBe(false);
  });

  it("returns null on a read error", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const { client } = createSupabaseMock(() => ({ error: { message: "down" } }));
      expect(await readPendingSubsidyCount(client as unknown as SupabaseServerClient, admin, FY)).toBeNull();
    } finally {
      log.mockRestore();
    }
  });
});
