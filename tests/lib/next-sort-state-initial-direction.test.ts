import { describe, expect, it } from "vitest";
import { nextSortState } from "@/lib/filter-params";

describe("nextSortState with an initial direction", () => {
  it("starts at the given direction, reverses it, then clears", () => {
    const first = nextSortState(null, "amount", "desc");
    expect(first).toEqual({ key: "amount", direction: "desc" });
    const second = nextSortState(first, "amount", "desc");
    expect(second).toEqual({ key: "amount", direction: "asc" });
    expect(nextSortState(second, "amount", "desc")).toBeNull();
  });

  it("starts another key at its own initial direction", () => {
    expect(
      nextSortState({ key: "date", direction: "asc" }, "amount", "desc"),
    ).toEqual({ key: "amount", direction: "desc" });
  });

  it("keeps the ascending-first behaviour when no direction is given", () => {
    expect(nextSortState(null, "name")).toEqual({ key: "name", direction: "asc" });
    expect(nextSortState({ key: "name", direction: "asc" }, "name")).toEqual({
      key: "name",
      direction: "desc",
    });
  });
});
