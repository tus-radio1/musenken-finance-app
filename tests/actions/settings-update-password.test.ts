import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createSupabaseMock } from "../helpers/supabase-mock";

const USER_ID = "11111111-1111-4111-8111-111111111111";
const NOW = new Date("2026-12-03T03:00:00.000Z");
const EXPIRES_AT = "2026-12-17T03:00:00.000Z";
const STRONG_PASSWORD = "NewPassw0rd";

const { getUser, updateUser, refreshSession, signOut, createClient } = vi.hoisted(() => ({
  getUser: vi.fn(),
  updateUser: vi.fn(),
  refreshSession: vi.fn(),
  signOut: vi.fn(),
  createClient: vi.fn(),
}));

let adminDb: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/utils/supabase/server", () => ({
  createClient,
  createAdminClient: vi.fn(() => adminDb.client),
}));

const { updateUserPassword } = await import("@/app/(authenticated)/settings/actions");

function userWith(appMetadata: Record<string, unknown>) {
  return {
    id: USER_ID,
    email: "4625001@ed.tus.ac.jp",
    user_metadata: { student_number: "4625001" },
    app_metadata: { provider: "email", ...appMetadata },
  };
}

const FLAGGED = { must_change_password: true, temp_password_expires_at: EXPIRES_AT };

let getUserById: ReturnType<typeof vi.fn>;

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(NOW);
  vi.spyOn(console, "error").mockImplementation(() => {});
  adminDb = createSupabaseMock(() => ({}));
  getUserById = vi.fn(async () => ({ data: { user: userWith(FLAGGED) }, error: null }));
  Object.assign(adminDb.authAdmin, { getUserById });
  createClient.mockResolvedValue({ auth: { getUser, updateUser, refreshSession, signOut } });
  getUser.mockResolvedValue({ data: { user: userWith(FLAGGED) }, error: null });
  updateUser.mockResolvedValue({ data: {}, error: null });
  refreshSession.mockResolvedValue({ data: {}, error: null });
  signOut.mockResolvedValue({ error: null });
});

afterEach(() => {
  vi.useRealTimers();
  vi.resetAllMocks();
});

describe("updateUserPassword", () => {
  it("changes the password, clears the forced-change flags and refreshes the session", async () => {
    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: true, requiresLogin: false });
    expect(updateUser).toHaveBeenCalledWith({ password: STRONG_PASSWORD });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledWith(USER_ID, {
      app_metadata: { must_change_password: null, temp_password_expires_at: null },
    });
    expect(refreshSession).toHaveBeenCalledTimes(1);
  });

  it("refreshes a session whose password flags were already clear", async () => {
    getUser.mockResolvedValue({ data: { user: userWith({}) }, error: null });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: true, requiresLogin: false });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(refreshSession).toHaveBeenCalledTimes(1);
  });

  it("rejects the derived initial password before calling Auth", async () => {
    const result = await updateUserPassword("25rc4625001");

    expect(result).toEqual({
      success: false,
      error: "初期パスワードと同じパスワードは使用できません",
    });
    expect(updateUser).not.toHaveBeenCalled();
  });

  it("maps Auth's same_password rejection to a specific message", async () => {
    updateUser.mockResolvedValue({
      data: {},
      error: { code: "same_password", message: "New password should be different" },
    });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({
      success: false,
      error: "現在のパスワードと同じパスワードは使用できません",
    });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("rejects a weak password without calling Auth", async () => {
    const result = await updateUserPassword("weakpass");

    expect(result.success).toBe(false);
    expect(updateUser).not.toHaveBeenCalled();
  });

  it("refuses a session whose temporary password has expired (exact boundary)", async () => {
    vi.setSystemTime(new Date(EXPIRES_AT));

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({
      success: false,
      error:
        "初期パスワードの有効期限が切れています。部員管理の権限者にパスワードの再発行を依頼してください。",
    });
    expect(updateUser).not.toHaveBeenCalled();
  });

  it("keeps flags that a concurrent reissue wrote after the change started", async () => {
    getUserById.mockResolvedValue({
      data: {
        user: userWith({
          must_change_password: true,
          temp_password_expires_at: "2026-12-10T03:00:00.000Z",
        }),
      },
      error: null,
    });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: true, requiresLogin: false });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(refreshSession).toHaveBeenCalledTimes(1);
  });

  it("reports a failure when the flags cannot be cleared", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValue({
      data: {},
      error: { message: "boom" },
    } as never);

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result.success).toBe(false);
    expect(result.error).toContain("パスワードは変更されましたが");
    expect(refreshSession).not.toHaveBeenCalled();
  });

  it("keeps the password change successful and signs out when session refresh fails", async () => {
    refreshSession.mockResolvedValue({ data: {}, error: { message: "hook failed" } });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: true, requiresLogin: true });
    expect(signOut).toHaveBeenCalledTimes(1);
  });

  it("requires a signed-in user", async () => {
    getUser.mockResolvedValue({ data: { user: null }, error: null });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: false, error: "認証が必要です" });
    expect(updateUser).not.toHaveBeenCalled();
  });

  it("maps an unexpected Auth error to a generic message without clearing flags", async () => {
    updateUser.mockResolvedValue({
      data: {},
      error: { code: "unexpected_failure", message: "auth down" },
    });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: false, error: "パスワードの更新に失敗しました" });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(getUserById).not.toHaveBeenCalled();
    expect(refreshSession).not.toHaveBeenCalled();
  });

  it("reports a flag-clear failure without writing when the latest user cannot be re-read", async () => {
    getUserById.mockResolvedValue({ data: { user: null }, error: { message: "read failed" } });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result.success).toBe(false);
    expect(result.error).toContain("パスワードは変更されましたが");
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(refreshSession).not.toHaveBeenCalled();
  });

  it("reports a flag-clear failure when the re-read returns no user", async () => {
    getUserById.mockResolvedValue({ data: { user: null }, error: null });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result.success).toBe(false);
    expect(result.error).toContain("パスワードは変更されましたが");
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("still reports the documented result when sign-out also fails after a refresh failure", async () => {
    refreshSession.mockResolvedValue({ data: {}, error: { message: "hook failed" } });
    signOut.mockResolvedValue({ error: { message: "sign-out failed" } });

    const result = await updateUserPassword(STRONG_PASSWORD);

    expect(result).toEqual({ success: true, requiresLogin: true });
    expect(signOut).toHaveBeenCalledTimes(1);
  });

  it("skips the initial-password check for a user without a student number", async () => {
    // Without a student number the derived initial password is unknown, so the
    // request falls through to the password policy instead of the initial check.
    getUser.mockResolvedValue({
      data: {
        user: {
          id: USER_ID,
          email: "ops@example.com",
          user_metadata: {},
          app_metadata: { provider: "email" },
        },
      },
      error: null,
    });

    const result = await updateUserPassword("25rc4625001");

    expect(result).toEqual({
      success: false,
      error: "パスワードは8文字以上で、大文字・小文字・数字を含む必要があります",
    });
    expect(updateUser).not.toHaveBeenCalled();
  });
});
