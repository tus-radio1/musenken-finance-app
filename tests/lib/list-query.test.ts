import { describe, expect, it } from "vitest";
import {
  LIST_PAGE_SIZE,
  SEARCH_MAX_LENGTH,
  buildContainsPattern,
  buildPageHref,
  pageIndexSchema,
  pageRange,
  shouldResetToFirstPage,
  searchTextSchema,
  toURLSearchParams,
} from "@/lib/list-query";

describe("buildContainsPattern", () => {
  it("wraps plain text for a partial match", () => {
    expect(buildContainsPattern("snack")).toBe("%snack%");
  });

  it("returns null for blank input", () => {
    expect(buildContainsPattern("")).toBeNull();
    expect(buildContainsPattern("  \t ")).toBeNull();
  });

  it("trims surrounding whitespace but keeps inner spaces", () => {
    expect(buildContainsPattern("  a b  ")).toBe("%a b%");
  });

  it("escapes backslash, percent and underscore as literal characters", () => {
    expect(buildContainsPattern("50%_off\\")).toBe("%50\\%\\_off\\\\%");
  });

  it("escapes the backslash first so it does not double-escape", () => {
    expect(buildContainsPattern("\\%")).toBe("%\\\\\\%%");
  });

  it("replaces * with a one-character wildcard because PostgREST maps * to %", () => {
    expect(buildContainsPattern("a*b")).toBe("%a_b%");
  });

  it("leaves PostgREST syntax characters alone (the value is a single filter)", () => {
    expect(buildContainsPattern("a,b).c(")).toBe("%a,b).c(%");
  });
});

describe("pageIndexSchema", () => {
  it.each([
    [undefined, 0],
    ["", 0],
    ["0", 0],
    ["3", 3],
    ["-1", 0],
    ["abc", 0],
    ["1.5", 0],
    ["99999999", 0],
  ])("parses %j as %j", (input, expected) => {
    expect(pageIndexSchema.parse(input)).toBe(expected);
  });
});

describe("searchTextSchema", () => {
  it("keeps typed whitespace so the input is not rewritten while typing", () => {
    expect(searchTextSchema.parse("foo ")).toBe("foo ");
  });

  it("truncates to the maximum length", () => {
    expect(searchTextSchema.parse("a".repeat(SEARCH_MAX_LENGTH + 20))).toHaveLength(
      SEARCH_MAX_LENGTH,
    );
  });

  it("falls back to empty for a non-string", () => {
    expect(searchTextSchema.parse(undefined)).toBe("");
  });
});

describe("pageRange", () => {
  it("maps a zero-based page to an inclusive range", () => {
    expect(pageRange(0)).toEqual({ from: 0, to: LIST_PAGE_SIZE - 1 });
    expect(pageRange(2)).toEqual({
      from: 2 * LIST_PAGE_SIZE,
      to: 3 * LIST_PAGE_SIZE - 1,
    });
  });
});

describe("toURLSearchParams", () => {
  it("uses the first value of repeated keys and skips undefined", () => {
    const params = toURLSearchParams({ a: ["1", "2"], b: undefined, c: "x" });
    expect(params.toString()).toBe("a=1&c=x");
  });
});

describe("buildPageHref", () => {
  const current = new URLSearchParams("q=snack&status=pending&page=1");

  it("keeps the filters and sets the page", () => {
    expect(buildPageHref("/applications", current, 2)).toBe(
      "/applications?q=snack&status=pending&page=2",
    );
  });

  it("drops page for the first page", () => {
    expect(buildPageHref("/applications", current, 0)).toBe(
      "/applications?q=snack&status=pending",
    );
  });

  it("returns the bare path when nothing remains", () => {
    expect(buildPageHref("/applications", new URLSearchParams("page=3"), 0)).toBe(
      "/applications",
    );
  });

  it("does not mutate the current params", () => {
    buildPageHref("/applications", current, 5);
    expect(current.get("page")).toBe("1");
  });
});

describe("shouldResetToFirstPage", () => {
  it("is false on the first page even when it is empty", () => {
    expect(shouldResetToFirstPage(0, 0, null)).toBe(false);
  });

  it("is true past the last page with no rows and no error", () => {
    expect(shouldResetToFirstPage(2, 0, null)).toBe(true);
  });

  it("is true when PostgREST reports an unsatisfiable range", () => {
    expect(shouldResetToFirstPage(3, 0, { code: "PGRST103" })).toBe(true);
  });

  it("is false when the page has rows", () => {
    expect(shouldResetToFirstPage(1, 4, null)).toBe(false);
  });

  it("does not hide an unrelated error", () => {
    expect(shouldResetToFirstPage(1, 0, { code: "42501" })).toBe(false);
  });
});
