// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, renderHook } from "@testing-library/react";
import { z } from "zod";

let currentSearch = "";
const replace = vi.fn();
vi.mock("next/navigation", () => ({
  useRouter: () => ({ replace }),
  usePathname: () => "/members",
  useSearchParams: () => new URLSearchParams(currentSearch),
}));

const { useFilterParams } = await import("@/components/filters/use-filter-params");

const schema = z.object({
  q: z.string().catch(""),
  grade: z.string().catch("all"),
});

function setBrowserUrl(search: string) {
  currentSearch = search;
  window.history.replaceState(null, "", `/members${search ? `?${search}` : ""}`);
}

beforeEach(() => {
  replace.mockReset();
  setBrowserUrl("");
});
afterEach(cleanup);

describe("useFilterParams", () => {
  it("reads values from the URL and uses defaults for the rest", () => {
    setBrowserUrl("q=abc");
    const { result } = renderHook(() => useFilterParams(schema));
    expect(result.current.values).toEqual({ q: "abc", grade: "all" });
  });

  it("writes a changed value with history.replaceState and never calls the router", () => {
    const spy = vi.spyOn(window.history, "replaceState");
    const { result } = renderHook(() => useFilterParams(schema));

    act(() => result.current.setParams({ q: "abc" }));

    expect(spy).toHaveBeenLastCalledWith(null, "", "/members?q=abc");
    expect(window.location.search).toBe("?q=abc");
    expect(replace).not.toHaveBeenCalled();
    spy.mockRestore();
  });

  it("removes default values and resets page", () => {
    setBrowserUrl("q=abc&grade=2&page=4&year=2026");
    const { result } = renderHook(() => useFilterParams(schema));

    act(() => result.current.setParams({ grade: "all" }));

    expect(window.location.search).toBe("?q=abc&year=2026");
  });

  it("clears the given keys back to their defaults", () => {
    setBrowserUrl("q=abc&grade=2");
    const { result } = renderHook(() => useFilterParams(schema));

    act(() => result.current.clearParams(["q", "grade"]));

    expect(window.location.search).toBe("");
  });

  it("builds on the latest browser URL when called twice in a row", () => {
    const { result } = renderHook(() => useFilterParams(schema));

    act(() => {
      result.current.setParams({ q: "a" });
      result.current.setParams({ grade: "2" });
    });

    expect(window.location.search).toBe("?q=a&grade=2");
  });

  it("navigates with router.replace without scrolling in router mode", () => {
    setBrowserUrl("year=2026&page=2");
    const { result } = renderHook(() => useFilterParams(schema, { mode: "router" }));

    act(() => result.current.setParams({ q: "abc" }));

    expect(replace).toHaveBeenCalledWith("/members?year=2026&q=abc", { scroll: false });
  });

  it("keeps both changes when router mode is called twice before the URL updates", () => {
    setBrowserUrl("year=2026");
    const { result } = renderHook(() => useFilterParams(schema, { mode: "router" }));

    act(() => {
      result.current.setParams({ q: "a" });
      result.current.setParams({ grade: "2" });
    });

    expect(replace).toHaveBeenNthCalledWith(1, "/members?year=2026&q=a", { scroll: false });
    expect(replace).toHaveBeenNthCalledWith(2, "/members?year=2026&q=a&grade=2", { scroll: false });
  });

  it("starts from the real URL again once the search params have changed", () => {
    const { result, rerender } = renderHook(() => useFilterParams(schema, { mode: "router" }));

    act(() => result.current.setParams({ q: "a" }));
    // the navigation committed, then the user changed the URL elsewhere
    currentSearch = "grade=3";
    rerender();
    act(() => result.current.setParams({ q: "b" }));

    expect(replace).toHaveBeenLastCalledWith("/members?grade=3&q=b", { scroll: false });
  });

  it("reports isPending only for router mode", () => {
    const history = renderHook(() => useFilterParams(schema));
    act(() => history.result.current.setParams({ q: "a" }));
    expect(history.result.current.isPending).toBe(false);

    const router = renderHook(() => useFilterParams(schema, { mode: "router" }));
    expect(router.result.current.isPending).toBe(false);
  });
});
