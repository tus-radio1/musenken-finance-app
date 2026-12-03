import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

const { getUser, signOut } = vi.hoisted(() => ({
  getUser: vi.fn(),
  signOut: vi.fn(),
}));

vi.mock("@supabase/ssr", () => ({
  createServerClient: vi.fn(() => ({ auth: { getUser, signOut } })),
}));

const { proxy } = await import("@/proxy");

const BASE = "http://localhost:3000";
const FUTURE = "2999-01-01T00:00:00.000Z";
const PAST = "2000-01-01T00:00:00.000Z";

function request(path: string, cookies: Record<string, string> = {}): NextRequest {
  const req = new NextRequest(new URL(path, BASE));
  Object.entries(cookies).forEach(([name, value]) => req.cookies.set(name, value));
  return req;
}

function signedIn(appMetadata: Record<string, unknown> | null) {
  getUser.mockResolvedValue({
    data: { user: appMetadata ? { id: "user-1", app_metadata: appMetadata } : null },
    error: null,
  });
}

function locationOf(response: Response): string | null {
  const location = response.headers.get("location");
  return location ? new URL(location).pathname + new URL(location).search : null;
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, "error").mockImplementation(() => {});
  signOut.mockResolvedValue({ error: null });
});

describe("proxy forced password change", () => {
  it("redirects a flagged user from any page to /settings", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: FUTURE });
    const response = await proxy(request("/members/manage"));
    expect(response.status).toBe(307);
    expect(locationOf(response)).toBe("/settings");
  });

  it.each(["/settings", "/settings/"])("lets a flagged user open %s", async (path) => {
    signedIn({ must_change_password: true, temp_password_expires_at: FUTURE });
    const response = await proxy(request(path));
    expect(response.headers.get("location")).toBeNull();
    expect(response.headers.get("x-middleware-next")).toBe("1");
  });

  it("sends a flagged user away from /login straight to /settings", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: FUTURE });
    const response = await proxy(request("/login"));
    expect(locationOf(response)).toBe("/settings");
  });

  it("answers 403 for API calls of a flagged user", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: FUTURE });
    const response = await proxy(request("/api/receipts?path=x"));
    expect(response.status).toBe(403);
  });

  it("signs out an expired user and redirects to /login with a reason", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: PAST });
    const response = await proxy(request("/settings"));
    expect(signOut).toHaveBeenCalledTimes(1);
    expect(locationOf(response)).toBe("/login?reason=temp_password_expired");
  });

  it("redirects an expired user on /login to the reason URL instead of looping", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: PAST });
    const response = await proxy(request("/login"));
    expect(signOut).toHaveBeenCalledTimes(1);
    expect(locationOf(response)).toBe("/login?reason=temp_password_expired");
  });

  it("preserves the expiry reason for an unauthenticated follow-up request", async () => {
    signedIn(null);
    const response = await proxy(request("/settings", { temp_password_expired_notice: "1" }));
    expect(signOut).not.toHaveBeenCalled();
    expect(locationOf(response)).toBe("/login?reason=temp_password_expired");
  });

  it("answers 401 for API calls of an expired user", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: PAST });
    const response = await proxy(request("/api/receipts"));
    expect(response.status).toBe(401);
  });

  it("deletes the auth cookies itself when signOut fails", async () => {
    signedIn({ must_change_password: true, temp_password_expires_at: PAST });
    signOut.mockResolvedValue({ error: { message: "network" } });
    const response = await proxy(
      request("/", { "sb-127-auth-token": "token", "sb-127-auth-token.0": "chunk", theme: "dark" }),
    );
    const setCookie = response.headers.get("set-cookie") ?? "";
    expect(setCookie).toContain("sb-127-auth-token=;");
    expect(setCookie).toContain("sb-127-auth-token.0=;");
    expect(setCookie).not.toContain("theme=");
    expect(locationOf(response)).toBe("/login?reason=temp_password_expired");
  });

  it("does not interfere with a user without the flags", async () => {
    signedIn({ provider: "email" });
    const response = await proxy(request("/members/manage"));
    expect(response.headers.get("location")).toBeNull();
    expect(signOut).not.toHaveBeenCalled();
  });

  it("still redirects anonymous users to /login", async () => {
    signedIn(null);
    const response = await proxy(request("/members"));
    expect(locationOf(response)).toBe("/login");
  });
});
