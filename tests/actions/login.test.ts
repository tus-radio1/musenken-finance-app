import { beforeEach, describe, expect, it, vi } from "vitest";
import { loginAction } from "@/app/login/actions";

const { ipCheck, accountCheck, signIn, signOut, createClient, getClientIp } = vi.hoisted(() => ({
  ipCheck: vi.fn(), accountCheck: vi.fn(), signIn: vi.fn(), signOut: vi.fn(), createClient: vi.fn(), getClientIp: vi.fn(),
}));
vi.mock("@/lib/rate-limit", () => ({
  loginRateLimiter: { check: ipCheck }, loginAccountRateLimiter: { check: accountCheck },
}));
vi.mock("@/lib/client-ip", () => ({ getClientIp }));
vi.mock("@/utils/supabase/server", () => ({ createClient }));

beforeEach(() => {
  vi.resetAllMocks();
  const allowed = { success: true, remaining: 1, resetAt: Date.now() + 900_000 };
  ipCheck.mockResolvedValue(allowed);
  accountCheck.mockResolvedValue(allowed);
  getClientIp.mockResolvedValue("203.0.113.1");
  createClient.mockResolvedValue({ auth: { signInWithPassword: signIn, signOut } });
  signIn.mockResolvedValue({ error: null });
  signOut.mockResolvedValue({ error: null });
});

describe("loginAction rate limits", () => {
  it.each([[false, true], [true, false], [false, false]])("blocks IP allowed=%s account allowed=%s", async (ipAllowed, accountAllowed) => {
    const resetAt = Date.now() + 900_000;
    ipCheck.mockResolvedValue({ success: ipAllowed, remaining: 0, resetAt });
    accountCheck.mockResolvedValue({ success: accountAllowed, remaining: 0, resetAt });
    expect(await loginAction("9900001", "password")).toEqual({
      error: "ログイン試行回数の上限に達しました。15分後に再試行してください。",
    });
    expect(ipCheck).toHaveBeenCalledWith("203.0.113.1");
    expect(accountCheck).toHaveBeenCalledWith("9900001");
    expect(createClient).not.toHaveBeenCalled();
    expect(signIn).not.toHaveBeenCalled();
  });

  it("authenticates when both buckets allow the normalized account", async () => {
    expect(await loginAction(" 9900001 ", "password")).toEqual({ success: true });
    expect(accountCheck).toHaveBeenCalledWith("9900001");
    expect(signIn).toHaveBeenCalledWith({ email: "9900001@ed.tus.ac.jp", password: "password" });
  });

  it("preserves the generic authentication error", async () => {
    signIn.mockResolvedValue({ error: {
      status: 400,
      code: "invalid_credentials",
      message: "Invalid login credentials",
    } });
    expect(await loginAction("9900001", "wrong")).toEqual({ error: "学籍番号またはパスワードが正しくありません" });
  });

  it.each([["123", "password"], ["9900001", ""]])("validates input before counting attempts", async (studentNumber, password) => {
    expect(await loginAction(studentNumber, password)).toHaveProperty("error");
    expect(ipCheck).not.toHaveBeenCalled();
    expect(accountCheck).not.toHaveBeenCalled();
  });
});

describe("loginAction temporary password expiry", () => {
  const EXPIRED_ERROR =
    "初期パスワードの有効期限が切れています。部員管理の権限者にパスワードの再発行を依頼してください。";
  const signedInWith = (appMetadata: Record<string, unknown>) => ({
    data: { user: { id: "user-1", app_metadata: appMetadata }, session: {} },
    error: null,
  });

  it("maps the observed custom-token-hook rejection to the expiry message", async () => {
    signIn.mockResolvedValue({
      data: { user: null, session: null },
      error: { status: 403, code: "unknown", message: "temp_password_expired" },
    });

    expect(await loginAction("9900001", "correct-temporary-password")).toEqual({
      error: EXPIRED_ERROR,
    });
    expect(signOut).not.toHaveBeenCalled();
  });

  it("maps the hook rejection regardless of the GoTrue error code", async () => {
    signIn.mockResolvedValue({
      data: { user: null, session: null },
      error: { status: 403, code: "hook_error", message: "temp_password_expired" },
    });

    expect(await loginAction("9900001", "correct-temporary-password")).toEqual({
      error: EXPIRED_ERROR,
    });
  });

  it.each([
    { status: 400, code: "invalid_credentials", message: "Invalid login credentials" },
    { status: 403, code: "unknown", message: "another hook error" },
    { status: 400, code: "unknown", message: "temp_password_expired" },
  ])("does not expose expiry for unrelated sign-in errors", async (error) => {
    signIn.mockResolvedValue({ data: { user: null, session: null }, error });

    expect(await loginAction("9900001", "wrong-password")).toEqual({
      error: "学籍番号またはパスワードが正しくありません",
    });
  });

  it("signs out and rejects an expired temporary password", async () => {
    signIn.mockResolvedValue(signedInWith({
      must_change_password: true,
      temp_password_expires_at: "2000-01-01T00:00:00.000Z",
    }));
    expect(await loginAction("9900001", "00rc9900001")).toEqual({ error: EXPIRED_ERROR });
    expect(signOut).toHaveBeenCalledTimes(1);
  });

  it("fails closed when a flagged user has no readable expiry", async () => {
    signIn.mockResolvedValue(signedInWith({ must_change_password: true }));
    expect(await loginAction("9900001", "00rc9900001")).toEqual({ error: EXPIRED_ERROR });
    expect(signOut).toHaveBeenCalledTimes(1);
  });

  it("lets a flagged user with a valid temporary password sign in", async () => {
    signIn.mockResolvedValue(signedInWith({
      must_change_password: true,
      temp_password_expires_at: "2999-01-01T00:00:00.000Z",
    }));
    expect(await loginAction("9900001", "00rc9900001")).toEqual({ success: true });
    expect(signOut).not.toHaveBeenCalled();
  });

  it("ignores an expiry left without the change flag", async () => {
    signIn.mockResolvedValue(signedInWith({ temp_password_expires_at: "2000-01-01T00:00:00.000Z" }));
    expect(await loginAction("9900001", "Passw0rd")).toEqual({ success: true });
    expect(signOut).not.toHaveBeenCalled();
  });
});
