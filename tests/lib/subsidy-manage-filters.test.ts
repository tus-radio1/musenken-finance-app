import { describe, expect, it } from "vitest";
import { buildFilterSearch, parseFilterParams } from "@/lib/filter-params";
import {
  effectiveManageFilters,
  filterAndSortSubsidies,
  hasActiveManageFilter,
  manageFilterParamsSchema,
  nextManageSortPatch,
  parseManageSortChoice,
  type FilterableSubsidy,
  type ManageFilterParams,
} from "@/lib/subsidy-manage-filters";

const parse = (query: string): ManageFilterParams =>
  parseFilterParams(manageFilterParamsSchema, new URLSearchParams(query));

const item = (overrides: Partial<FilterableSubsidy> & { id: string }) => ({
  category: "activity",
  term: 1,
  name: "合宿",
  applicant_id: "u1",
  status: "pending",
  created_at: "2026-05-01T00:00:00Z",
  requested_amount: 1000,
  ...overrides,
});

const ITEMS = [
  item({ id: "a", name: "Camp 合宿", created_at: "2026-05-01T00:00:00Z", requested_amount: 3000 }),
  item({ id: "b", name: "大会参加", category: "league", term: 2, applicant_id: "u2", status: "approved", created_at: "2026-06-01T00:00:00Z", requested_amount: 500 }),
  item({ id: "c", name: "特別機材", category: "special", term: 3, applicant_id: "u2", status: "pending", created_at: "2026-04-01T00:00:00Z", requested_amount: 9000 }),
];
const ids = (query: string) =>
  filterAndSortSubsidies(ITEMS, parse(query)).map((row) => row.id);

describe("manageFilterParamsSchema", () => {
  it("defaults to no filter and newest first", () => {
    expect(parse("")).toEqual({
      q: "",
      category: "all",
      term: "all",
      applicant: "",
      status: "all",
      sort: "created_at",
      dir: "desc",
    });
  });

  it("falls back to the defaults for unknown values", () => {
    expect(parse("category=x&term=9&status=x&sort=name&dir=up")).toMatchObject({
      category: "all",
      term: "all",
      status: "all",
      sort: "created_at",
      dir: "desc",
    });
  });

  it("keeps status=pending, so the home link can use it", () => {
    expect(parse("status=pending").status).toBe("pending");
  });

  it("drops defaults and keeps the year when serialising", () => {
    const search = buildFilterSearch(
      manageFilterParamsSchema,
      new URLSearchParams("year=2025&status=pending"),
      { status: "all", sort: "created_at", dir: "desc", q: "合宿" },
    );
    expect(search).toBe("year=2025&q=%E5%90%88%E5%AE%BF");
  });
});

describe("filterAndSortSubsidies", () => {
  it("sorts by newest application first by default", () => {
    expect(ids("")).toEqual(["b", "a", "c"]);
  });

  it("filters by name case-insensitively", () => {
    expect(ids("q=camp")).toEqual(["a"]);
    expect(ids("q=%20%20")).toEqual(["b", "a", "c"]);
  });

  it("filters by category, term, applicant and status", () => {
    expect(ids("category=league")).toEqual(["b"]);
    expect(ids("term=3")).toEqual(["c"]);
    expect(ids("applicant=u2")).toEqual(["b", "c"]);
    expect(ids("status=pending")).toEqual(["a", "c"]);
    expect(ids("applicant=u2&status=pending")).toEqual(["c"]);
  });

  it("sorts by requested amount in both directions", () => {
    expect(ids("sort=requested_amount&dir=desc")).toEqual(["c", "a", "b"]);
    expect(ids("sort=requested_amount&dir=asc")).toEqual(["b", "a", "c"]);
  });

  it("does not mutate the input", () => {
    const before = ITEMS.map((row) => row.id);
    filterAndSortSubsidies(ITEMS, parse("sort=requested_amount"));
    expect(ITEMS.map((row) => row.id)).toEqual(before);
  });
});

describe("effectiveManageFilters / hasActiveManageFilter", () => {
  it("resets an applicant that is not in the list", () => {
    expect(effectiveManageFilters(parse("applicant=gone"), ["u1"]).applicant).toBe("");
    expect(effectiveManageFilters(parse("applicant=u1"), ["u1"]).applicant).toBe("u1");
  });

  it("ignores the sort when deciding whether a filter is active", () => {
    expect(hasActiveManageFilter(parse("sort=requested_amount&dir=asc"))).toBe(false);
    for (const query of ["q=a", "category=league", "term=1", "applicant=u1", "status=pending"]) {
      expect(hasActiveManageFilter(parse(query))).toBe(true);
    }
  });
});

describe("sort controls", () => {
  it("flips the direction of the active column", () => {
    expect(nextManageSortPatch(parse(""), "created_at")).toEqual({ sort: "created_at", dir: "asc" });
    expect(nextManageSortPatch(parse("dir=asc"), "created_at")).toEqual({ sort: "created_at", dir: "desc" });
  });

  it("starts another column newest or largest first", () => {
    expect(nextManageSortPatch(parse(""), "requested_amount")).toEqual({
      sort: "requested_amount",
      dir: "desc",
    });
  });

  it("parses the mobile sort choice and rejects bad values", () => {
    expect(parseManageSortChoice("requested_amount:asc")).toEqual({ sort: "requested_amount", dir: "asc" });
    expect(parseManageSortChoice("name:asc")).toBeNull();
    expect(parseManageSortChoice("created_at")).toBeNull();
  });
});
