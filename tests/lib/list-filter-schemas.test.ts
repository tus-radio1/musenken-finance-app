import { describe, expect, it } from "vitest";
import {
  applicationFilterSchema,
  applicationSortState,
  hasActiveApplicationFilter,
  nextApplicationSortPatch,
  resolveVisibleGroup,
} from "@/lib/application-filters";
import {
  hasActiveSubsidyItemFilter,
  nextSubsidyItemSortPatch,
  subsidyItemFilterSchema,
} from "@/lib/subsidy-item-filters";
import { buildFilterSearch, parseFilterParams } from "@/lib/filter-params";

const GROUP_ID = "e2e00000-0000-4000-8000-000000000001";
const parseApp = (query: string) =>
  parseFilterParams(applicationFilterSchema, new URLSearchParams(query));
const parseSubsidy = (query: string) =>
  parseFilterParams(subsidyItemFilterSchema, new URLSearchParams(query));

describe("applicationFilterSchema", () => {
  it("uses defaults for an empty query", () => {
    expect(parseApp("")).toEqual({
      q: "",
      status: "all",
      income: "all",
      group: "all",
      sort: undefined,
      dir: "asc",
      page: 0,
    });
  });

  it("reads valid values", () => {
    const filters = parseApp(
      `q=snack&status=pending&income=expense&group=${GROUP_ID}&sort=amount&dir=desc&page=2`,
    );
    expect(filters).toMatchObject({
      q: "snack",
      status: "pending",
      income: "expense",
      group: GROUP_ID,
      sort: "amount",
      dir: "desc",
      page: 2,
    });
  });

  it("falls back to defaults for invalid values", () => {
    const filters = parseApp(
      "status=bogus&income=x&group=not-a-uuid&sort=description&dir=up&page=-4",
    );
    expect(filters).toMatchObject({
      status: "all",
      income: "all",
      group: "all",
      sort: undefined,
      dir: "asc",
      page: 0,
    });
  });

  it("detects whether any filter is active (sort and page are not filters)", () => {
    expect(hasActiveApplicationFilter(parseApp("sort=date&dir=asc&page=3"))).toBe(false);
    expect(hasActiveApplicationFilter(parseApp("q=x"))).toBe(true);
    expect(hasActiveApplicationFilter(parseApp("status=pending"))).toBe(true);
    expect(hasActiveApplicationFilter(parseApp("q=%20%20"))).toBe(false);
  });

  it("drops a group the viewer cannot see", () => {
    const filters = parseApp(`group=${GROUP_ID}`);
    expect(resolveVisibleGroup(filters, []).group).toBe("all");
    expect(resolveVisibleGroup(filters, [GROUP_ID]).group).toBe(GROUP_ID);
  });

  it("cycles the sort asc, desc, then off", () => {
    let filters = parseApp("");
    const step = (patch: { sort: string | undefined; dir: string }) => {
      const query = buildFilterSearch(
        applicationFilterSchema,
        new URLSearchParams(),
        patch,
      );
      filters = parseApp(query);
    };
    step(nextApplicationSortPatch(filters, "date"));
    expect(applicationSortState(filters)).toEqual({ key: "date", direction: "asc" });
    step(nextApplicationSortPatch(filters, "date"));
    expect(applicationSortState(filters)).toEqual({ key: "date", direction: "desc" });
    step(nextApplicationSortPatch(filters, "date"));
    expect(applicationSortState(filters)).toBeNull();
  });

  it("starts 金額 descending, then ascending, then off", () => {
    const first = nextApplicationSortPatch(parseApp(""), "amount");
    expect(first).toEqual({ sort: "amount", dir: "desc" });
    const second = nextApplicationSortPatch(
      parseApp("sort=amount&dir=desc"),
      "amount",
    );
    expect(second).toEqual({ sort: "amount", dir: "asc" });
    const third = nextApplicationSortPatch(
      parseApp("sort=amount&dir=asc"),
      "amount",
    );
    expect(third.sort).toBeUndefined();
  });

  it("removes default values and resets page when a filter changes", () => {
    const search = buildFilterSearch(
      applicationFilterSchema,
      new URLSearchParams("status=pending&page=3"),
      { status: "all" },
    );
    expect(search).toBe("");
  });
});

describe("subsidyItemFilterSchema", () => {
  it("uses defaults for an empty query", () => {
    const filters = parseSubsidy("");
    expect(filters).toMatchObject({
      q: "",
      category: "all",
      income: "all",
      group: "all",
      status: "all",
      page: 0,
    });
    expect(filters.sort).toBeUndefined();
  });

  it("reads valid values", () => {
    expect(
      parseSubsidy(
        `q=radio&category=league&income=income&group=${GROUP_ID}&status=accounting_received&sort=requested_amount&dir=desc&page=1`,
      ),
    ).toMatchObject({
      q: "radio",
      category: "league",
      income: "income",
      group: GROUP_ID,
      status: "accounting_received",
      sort: "requested_amount",
      dir: "desc",
      page: 1,
    });
  });

  it("falls back to defaults for invalid values", () => {
    const filters = parseSubsidy("category=x&income=y&group=1&status=z&sort=name&page=abc");
    expect(filters).toMatchObject({
      category: "all",
      income: "all",
      group: "all",
      status: "all",
      page: 0,
    });
    expect(filters.sort).toBeUndefined();
  });

  it("detects active filters", () => {
    expect(hasActiveSubsidyItemFilter(parseSubsidy("sort=created_at&page=2"))).toBe(false);
    expect(hasActiveSubsidyItemFilter(parseSubsidy("category=special"))).toBe(true);
  });

  it("starts 申請日 ascending and 申請金額 descending, as before", () => {
    expect(nextSubsidyItemSortPatch(parseSubsidy(""), "created_at")).toEqual({
      sort: "created_at",
      dir: "asc",
    });
    expect(nextSubsidyItemSortPatch(parseSubsidy(""), "requested_amount")).toEqual({
      sort: "requested_amount",
      dir: "desc",
    });
  });
});
