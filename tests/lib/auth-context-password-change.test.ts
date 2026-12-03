import { beforeEach, describe, expect, it, vi } from "vitest";
import { createClient } from "@/utils/supabase/server";
import { resolveAuthContext, resolveAuthWithRoles } from "@/lib/auth/context";

vi.mock("server-only", () => ({}));
vi.mock("@/utils/supabase/server", () => ({ createClient: vi.fn() }));

const PASSWORD_CHANGE_REQUIRED_ERROR =
  "パスワードの変更が必要です。設定画面でパスワードを変更してください";

function mockUser(appMetadata: Record<string, unknown>) {
  const getUser = vi.fn().mockResolvedValue({
    data: {
      user: {
        id: "user-a",
        email: "1234567@ed.tus.ac.jp",
        user_metadata: {},
        app_metadata: appMetadata,
      },
    },
    error: null,
  });
  vi.mocked(createClient).mockResolvedValue(
    { auth: { getUser } } as unknown as Awaited<ReturnType<typeof createClient>>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("resolveAuthContext password-change guard", () => {
  it("rejects a user who still has to change a temporary password", async () => {
    mockUser({ must_change_password: true, temp_password_expires_at: "2999-01-01T00:00:00Z" });
    expect(await resolveAuthContext()).toEqual({
      ok: false,
      error: PASSWORD_CHANGE_REQUIRED_ERROR,
    });
  });

  it("rejects a user whose temporary password has expired", async () => {
    mockUser({ must_change_password: true, temp_password_expires_at: "2000-01-01T00:00:00Z" });
    expect(await resolveAuthContext()).toMatchObject({ ok: false });
  });

  it("propagates the rejection through resolveAuthWithRoles without a role lookup", async () => {
    mockUser({ must_change_password: true, temp_password_expires_at: "2999-01-01T00:00:00Z" });
    expect(await resolveAuthWithRoles()).toEqual({
      ok: false,
      error: PASSWORD_CHANGE_REQUIRED_ERROR,
    });
  });

  it("allows a flagged user when the caller opts in (render and logout)", async () => {
    mockUser({ must_change_password: true, temp_password_expires_at: "2999-01-01T00:00:00Z" });
    const result = await resolveAuthContext({ allowPendingPasswordChange: true });
    expect(result.ok).toBe(true);
  });

  it("allows a user without the flags", async () => {
    mockUser({ provider: "email" });
    const result = await resolveAuthContext();
    expect(result.ok).toBe(true);
  });
});
