import { describe, expect, it, vi } from "vitest";
import {
  readMySubsidyItems,
  readMySubsidySummaryRows,
  summarizeSubsidyItems,
} from "@/lib/subsidy-items-data";
import {
  subsidyItemFilterSchema,
  type SubsidyItemFilters,
} from "@/lib/subsidy-item-filters";
import { parseFilterParams } from "@/lib/filter-params";
import { LIST_PAGE_SIZE } from "@/lib/list-query";
import type { SupabaseServerClient } from "@/lib/auth/types";
import { hasFilter, type QueryCall } from "../helpers/supabase-mock";
import { createIlikeSupabaseMock } from "../helpers/ilike-supabase-mock";

vi.mock("server-only", () => ({}));

const APPLICANT = "applicant-1";
const GROUP_ID = "e2e00000-0000-4000-8000-000000000001";

async function run(query: string) {
  const db = createIlikeSupabaseMock(() => ({ data: [], count: 0 }));
  const filters: SubsidyItemFilters = parseFilterParams(
    subsidyItemFilterSchema,
    new URLSearchParams(query),
  );
  await readMySubsidyItems(db.client as unknown as SupabaseServerClient, APPLICANT, filters);
  return db.calls[0];
}

const args = (call: QueryCall, method: string) =>
  call.filters.filter((f) => f.method === method).map((f) => f.args);

describe("readMySubsidyItems", () => {
  it("scopes to the applicant's own undeleted items", async () => {
    const call = await run("");
    expect(call.table).toBe("subsidy_items");
    expect(args(call, "eq")).toEqual([["applicant_id", APPLICANT]]);
    expect(args(call, "is")).toEqual([["deleted_at", null]]);
  });

  it("orders newest first with an id tie-break by default", async () => {
    const call = await run("");
    expect(args(call, "order")).toEqual([
      ["created_at", { ascending: false }],
      ["id", { ascending: false }],
    ]);
  });

  it("sorts by requested amount and keeps the tie-breaks", async () => {
    const call = await run("sort=requested_amount&dir=asc");
    expect(args(call, "order")).toEqual([
      ["requested_amount", { ascending: true }],
      ["created_at", { ascending: false }],
      ["id", { ascending: false }],
    ]);
  });

  it("applies every filter on the server", async () => {
    const call = await run(
      `q=radio&category=league&income=expense&group=${GROUP_ID}&status=pending`,
    );
    expect(args(call, "ilike")).toEqual([["name", "%radio%"]]);
    expect(args(call, "eq")).toEqual(
      expect.arrayContaining([
        ["category", "league"],
        ["income_type", "expense"],
        ["accounting_group_id", GROUP_ID],
        ["status", "pending"],
      ]),
    );
  });

  it("escapes wildcard characters and never uses or()", async () => {
    const call = await run("q=" + encodeURIComponent("5%_,x"));
    expect(args(call, "ilike")).toEqual([["name", "%5\\%\\_,x%"]]);
    expect(hasFilter(call, "or")).toBe(false);
  });

  it("ignores invalid values", async () => {
    const call = await run("category=x&status=y&income=z&group=1");
    expect(args(call, "eq")).toEqual([["applicant_id", APPLICANT]]);
  });

  it("requests the range for the page", async () => {
    const call = await run("page=1");
    expect(args(call, "range")).toEqual([[LIST_PAGE_SIZE, 2 * LIST_PAGE_SIZE - 1]]);
  });
});

describe("readMySubsidySummaryRows", () => {
  it("reads every own undeleted item, ignoring filters, sort and range", async () => {
    const db = createIlikeSupabaseMock(() => ({ data: [] }));
    await readMySubsidySummaryRows(db.client as unknown as SupabaseServerClient, APPLICANT);
    const call = db.calls[0];
    expect(call.table).toBe("subsidy_items");
    expect(args(call, "eq")).toEqual([["applicant_id", APPLICANT]]);
    expect(args(call, "is")).toEqual([["deleted_at", null]]);
    expect(hasFilter(call, "range")).toBe(false);
    expect(hasFilter(call, "order")).toBe(false);
    expect(hasFilter(call, "ilike")).toBe(false);
  });
});

describe("summarizeSubsidyItems", () => {
  it("counts pending items, categories, the total and the requested sum", () => {
    expect(
      summarizeSubsidyItems([
        { category: "activity", status: "pending", requested_amount: 1000 },
        { category: "activity", status: "approved", requested_amount: 2000 },
        { category: "league", status: "pending", requested_amount: 500 },
        { category: "special", status: "rejected", requested_amount: 250 },
      ]),
    ).toEqual({
      pendingCount: 2,
      totalRequested: 3750,
      categoryCounts: { activity: 2, league: 1, special: 1 },
      totalCount: 4,
    });
  });

  it("returns zeros for no items", () => {
    expect(summarizeSubsidyItems([])).toEqual({
      pendingCount: 0,
      totalRequested: 0,
      categoryCounts: { activity: 0, league: 0, special: 0 },
      totalCount: 0,
    });
  });
});
