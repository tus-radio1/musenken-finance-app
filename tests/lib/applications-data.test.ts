import { describe, expect, it, vi } from "vitest";
import { readApplications } from "@/lib/applications-data";
import { applicationFilterSchema, type ApplicationFilters } from "@/lib/application-filters";
import { parseFilterParams } from "@/lib/filter-params";
import { LIST_PAGE_SIZE } from "@/lib/list-query";
import type { SupabaseServerClient } from "@/lib/auth/types";
import { hasFilter, type QueryCall } from "../helpers/supabase-mock";
import { createIlikeSupabaseMock } from "../helpers/ilike-supabase-mock";

vi.mock("server-only", () => ({}));

const USER = "user-1";
const GROUP_ID = "e2e00000-0000-4000-8000-000000000001";

async function run(query: string) {
  const db = createIlikeSupabaseMock(() => ({ data: [], count: 0 }));
  const filters: ApplicationFilters = parseFilterParams(
    applicationFilterSchema,
    new URLSearchParams(query),
  );
  await readApplications(db.client as unknown as SupabaseServerClient, USER, filters);
  return db.calls[0];
}

const args = (call: QueryCall, method: string) =>
  call.filters.filter((f) => f.method === method).map((f) => f.args);

describe("readApplications", () => {
  it("always scopes to the user's own undeleted rows with an exact count", async () => {
    const call = await run("");
    expect(call.table).toBe("transactions");
    expect(args(call, "eq")).toEqual([["created_by", USER]]);
    expect(args(call, "is")).toEqual([["deleted_at", null]]);
    expect(call.filters.some((f) => f.method === "ilike")).toBe(false);
  });

  it("orders by date desc with created_at and id tie-breaks by default", async () => {
    const call = await run("");
    expect(args(call, "order")).toEqual([
      ["date", { ascending: false }],
      ["created_at", { ascending: false }],
      ["id", { ascending: false }],
    ]);
  });

  it("keeps the tie-breaks after an explicit date sort", async () => {
    const call = await run("sort=date&dir=asc");
    expect(args(call, "order")).toEqual([
      ["date", { ascending: true }],
      ["created_at", { ascending: false }],
      ["id", { ascending: false }],
    ]);
  });

  it("sorts by the absolute amount (amount_abs), then date, created_at and id", async () => {
    const call = await run("sort=amount&dir=desc");
    expect(args(call, "order")).toEqual([
      ["amount_abs", { ascending: false }],
      ["date", { ascending: false }],
      ["created_at", { ascending: false }],
      ["id", { ascending: false }],
    ]);
  });

  it("applies every filter on the server", async () => {
    const call = await run(`q=snack&status=pending&income=expense&group=${GROUP_ID}`);
    expect(args(call, "ilike")).toEqual([["description", "%snack%"]]);
    expect(args(call, "eq")).toEqual(
      expect.arrayContaining([
        ["approval_status", "pending"],
        ["accounting_group_id", GROUP_ID],
      ]),
    );
    expect(args(call, "lt")).toEqual([["amount", 0]]);
  });

  it("treats income as amount >= 0", async () => {
    const call = await run("income=income");
    expect(args(call, "gte")).toEqual([["amount", 0]]);
    expect(hasFilter(call, "lt")).toBe(false);
  });

  it("escapes wildcard characters in the search text", async () => {
    const call = await run("q=" + encodeURIComponent("100%_a\\b"));
    expect(args(call, "ilike")).toEqual([["description", "%100\\%\\_a\\\\b%"]]);
  });

  it("never builds an or() filter from user input", async () => {
    const call = await run("q=" + encodeURIComponent("a,description.eq.x"));
    expect(hasFilter(call, "or")).toBe(false);
  });

  it("ignores invalid enum values instead of filtering on them", async () => {
    const call = await run("status=bogus&income=nope&group=zzz");
    expect(args(call, "eq")).toEqual([["created_by", USER]]);
    expect(hasFilter(call, "lt")).toBe(false);
    expect(hasFilter(call, "gte")).toBe(false);
  });

  it("requests the range for the page", async () => {
    const call = await run("page=2");
    expect(args(call, "range")).toEqual([[2 * LIST_PAGE_SIZE, 3 * LIST_PAGE_SIZE - 1]]);
  });
});
