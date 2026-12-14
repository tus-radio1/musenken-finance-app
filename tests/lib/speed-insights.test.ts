import { afterEach, describe, expect, it, vi } from "vitest";
import { dropQueryAndHash, isSpeedInsightsEnabled } from "@/lib/speed-insights";

afterEach(() => vi.unstubAllEnvs());

describe("isSpeedInsightsEnabled", () => {
  it.each([
    ["production", true],
    ["preview", false],
    ["development", false],
    ["", false],
    [undefined, false],
  ])("returns %s → %s", (vercelEnv, expected) => {
    expect(isSpeedInsightsEnabled(vercelEnv)).toBe(expected);
  });

  it("reads VERCEL_ENV when no argument is given", () => {
    vi.stubEnv("VERCEL_ENV", "production");
    expect(isSpeedInsightsEnabled()).toBe(true);

    vi.stubEnv("VERCEL_ENV", "preview");
    expect(isSpeedInsightsEnabled()).toBe(false);
  });
});

describe("dropQueryAndHash", () => {
  it("removes the query string and fragment from the reported URL", () => {
    const event = {
      type: "vital" as const,
      url: "https://example.com/members/manage?q=%E5%B1%B1%E7%94%B0&page=2#top",
      route: "/members/manage",
    };

    expect(dropQueryAndHash(event)).toEqual({
      type: "vital",
      url: "https://example.com/members/manage",
      route: "/members/manage",
    });
  });

  it("keeps a URL without query or fragment unchanged", () => {
    const event = { type: "vital" as const, url: "https://example.com/ledger" };

    expect(dropQueryAndHash(event)).toEqual(event);
  });

  it("does not mutate the event it receives", () => {
    const event = { type: "vital" as const, url: "https://example.com/?a=1" };

    dropQueryAndHash(event);

    expect(event.url).toBe("https://example.com/?a=1");
  });
});
