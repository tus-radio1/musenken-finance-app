import { describe, expect, it } from "vitest";
import { z } from "zod";
import {
  buildFilterSearch,
  buildHref,
  buildYearHref,
  nextSortState,
  parseFilterParams,
  parseListParam,
  serializeFilterParam,
} from "@/lib/filter-params";

const schema = z.object({
  q: z.string().catch(""),
  status: z.enum(["all", "pending", "approved"]).catch("all"),
  tags: z
    .string()
    .catch("")
    .transform((value) => parseListParam(value)),
  active: z
    .string()
    .catch("")
    .transform((value) => value === "1"),
});

describe("serializeFilterParam", () => {
  it("serializes empty values to an empty string", () => {
    expect(serializeFilterParam(undefined)).toBe("");
    expect(serializeFilterParam(null)).toBe("");
    expect(serializeFilterParam(false)).toBe("");
    expect(serializeFilterParam([])).toBe("");
  });

  it("serializes booleans, numbers and lists", () => {
    expect(serializeFilterParam(true)).toBe("1");
    expect(serializeFilterParam(2)).toBe("2");
    expect(serializeFilterParam(["a", "b"])).toBe("a,b");
  });
});

describe("parseListParam", () => {
  it("splits on commas, trims and drops empty items", () => {
    expect(parseListParam(" a, b ,,c")).toEqual(["a", "b", "c"]);
    expect(parseListParam("")).toEqual([]);
  });
});

describe("parseFilterParams", () => {
  it("returns the defaults for an empty query", () => {
    expect(parseFilterParams(schema, new URLSearchParams(""))).toEqual({
      q: "",
      status: "all",
      tags: [],
      active: false,
    });
  });

  it("reads valid values and the first of repeated keys", () => {
    const values = parseFilterParams(
      schema,
      new URLSearchParams("q=abc&q=zzz&status=pending&tags=x,y&active=1"),
    );
    expect(values).toEqual({
      q: "abc",
      status: "pending",
      tags: ["x", "y"],
      active: true,
    });
  });

  it("falls back to the default for an invalid value", () => {
    const values = parseFilterParams(
      schema,
      new URLSearchParams("status=bogus&active=yes"),
    );
    expect(values.status).toBe("all");
    expect(values.active).toBe(false);
  });
});

describe("schemas without a catch on every field", () => {
  const strict = z.object({ status: z.enum(["pending", "approved"]) });

  it("does not throw on a tampered URL and returns an empty object", () => {
    expect(parseFilterParams(strict, new URLSearchParams("status=bogus"))).toEqual({});
    expect(parseFilterParams(strict, new URLSearchParams("status=pending"))).toEqual({
      status: "pending",
    });
  });

  it("still builds a query without defaults to compare against", () => {
    expect(buildFilterSearch(strict, new URLSearchParams(""), { status: "approved" })).toBe(
      "status=approved",
    );
    expect(
      buildFilterSearch(strict, new URLSearchParams("status=approved"), { status: "" }),
    ).toBe("");
  });
});

describe("buildFilterSearch", () => {
  it("sets a changed value", () => {
    expect(
      buildFilterSearch(schema, new URLSearchParams(""), { q: "abc" }),
    ).toBe("q=abc");
  });

  it("removes keys that equal the default or are empty", () => {
    const current = new URLSearchParams("q=abc&status=pending&tags=x&active=1");
    expect(
      buildFilterSearch(schema, current, {
        q: "",
        status: "all",
        tags: [],
        active: false,
      }),
    ).toBe("");
  });

  it("serializes lists and booleans", () => {
    expect(
      buildFilterSearch(schema, new URLSearchParams(""), {
        tags: ["x", "y"],
        active: true,
      }),
    ).toBe("tags=x%2Cy&active=1");
  });

  it("keeps keys outside the schema and resets page", () => {
    const current = new URLSearchParams("year=2026&page=3&q=old");
    expect(buildFilterSearch(schema, current, { q: "new" })).toBe(
      "year=2026&q=new",
    );
  });

  it("honours custom reset keys", () => {
    const current = new URLSearchParams("p=2&page=3");
    expect(buildFilterSearch(schema, current, { q: "a" }, ["p"])).toBe(
      "page=3&q=a",
    );
  });

  it("does not mutate the current params", () => {
    const current = new URLSearchParams("q=old");
    buildFilterSearch(schema, current, { q: "new" });
    expect(current.toString()).toBe("q=old");
  });
});

describe("buildHref", () => {
  it("omits the question mark for an empty query", () => {
    expect(buildHref("/members", "")).toBe("/members");
    expect(buildHref("/members", "q=a")).toBe("/members?q=a");
  });
});

describe("nextSortState", () => {
  it("cycles ascending, descending, then none for the same key", () => {
    const asc = nextSortState(null, "name");
    expect(asc).toEqual({ key: "name", direction: "asc" });
    const desc = nextSortState(asc, "name");
    expect(desc).toEqual({ key: "name", direction: "desc" });
    expect(nextSortState(desc, "name")).toBeNull();
  });

  it("restarts at ascending when another key is chosen", () => {
    expect(nextSortState({ key: "name", direction: "desc" }, "grade")).toEqual({
      key: "grade",
      direction: "asc",
    });
  });
});

describe("buildYearHref", () => {
  it("keeps other filters and drops the page", () => {
    expect(
      buildYearHref("/subsidies/manage", new URLSearchParams("q=a&page=2&year=2025"), 2026),
    ).toBe("/subsidies/manage?q=a&year=2026");
  });

  it("works without any existing query", () => {
    expect(buildYearHref("/budget", new URLSearchParams(""), 2026)).toBe(
      "/budget?year=2026",
    );
  });
});
