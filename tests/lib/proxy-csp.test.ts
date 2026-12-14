import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

type CookieOptions = {
  cookies: {
    setAll: (
      cookies: { name: string; value: string; options: Record<string, unknown> }[],
      headers: Record<string, string>,
    ) => void;
  };
};

const { getUser, createServerClient } = vi.hoisted(() => {
  const getUser = vi.fn();
  return {
    getUser,
    createServerClient: vi.fn<(url: string, key: string, options: CookieOptions) => unknown>(() => ({
      auth: { getUser },
    })),
  };
});

vi.mock("@supabase/ssr", () => ({ createServerClient }));

const { proxy } = await import("@/proxy");

const BASE = "http://localhost:3000";

function signedIn(signed: boolean) {
  getUser.mockResolvedValue({
    data: { user: signed ? { id: "user-1", app_metadata: {} } : null },
    error: null,
  });
}

function nonceOf(csp: string | null): string | undefined {
  return csp?.match(/'nonce-([^']+)'/)?.[1];
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("proxy Content-Security-Policy", () => {
  it("sends a nonce-based CSP and forwards the same nonce to rendering", async () => {
    signedIn(true);

    const response = await proxy(new NextRequest(new URL("/ledger", BASE)));

    const csp = response.headers.get("content-security-policy");
    const nonce = nonceOf(csp);
    expect(nonce).toBeTruthy();
    expect(response.headers.get("x-middleware-request-x-nonce")).toBe(nonce);
    expect(response.headers.get("x-middleware-request-content-security-policy")).toBe(csp);
  });

  it("uses a fresh nonce for every request", async () => {
    signedIn(true);

    const first = await proxy(new NextRequest(new URL("/", BASE)));
    const second = await proxy(new NextRequest(new URL("/", BASE)));

    expect(nonceOf(first.headers.get("content-security-policy"))).not.toBe(
      nonceOf(second.headers.get("content-security-policy")),
    );
  });

  it("keeps refreshed auth cookies and the nonce on the forwarded request", async () => {
    getUser.mockImplementation(async () => {
      const options = createServerClient.mock.calls[0][2];
      options.cookies.setAll(
        [{ name: "sb-ref-auth-token", value: "refreshed", options: {} }],
        { "cache-control": "private, no-store" },
      );
      return { data: { user: { id: "user-1", app_metadata: {} } }, error: null };
    });

    const response = await proxy(new NextRequest(new URL("/", BASE)));

    expect(response.headers.get("x-middleware-request-cookie")).toContain("sb-ref-auth-token=refreshed");
    expect(response.headers.get("x-middleware-request-x-nonce")).toBe(
      nonceOf(response.headers.get("content-security-policy")),
    );
    expect(response.headers.get("cache-control")).toBe("private, no-store");
  });

  it("puts the CSP on redirects as well", async () => {
    signedIn(false);

    const response = await proxy(new NextRequest(new URL("/ledger", BASE)));

    expect(response.status).toBe(307);
    expect(nonceOf(response.headers.get("content-security-policy"))).toBeTruthy();
  });

  it("leaves static files without a CSP or a session lookup", async () => {
    const response = await proxy(new NextRequest(new URL("/logo.svg", BASE)));

    expect(response.headers.get("content-security-policy")).toBeNull();
    expect(getUser).not.toHaveBeenCalled();
  });
});
