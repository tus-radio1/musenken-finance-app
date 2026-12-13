import { beforeEach, describe, expect, it, vi } from "vitest";
import { ROLE_LOOKUP_ERROR, resolveAuthWithRoles } from "@/lib/auth/context";
import { buildRoleAccess } from "@/lib/roles/parse";
import { throwMonitoringCheckError } from "@/app/(authenticated)/admin/monitoring/actions";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: vi.fn(),
  ROLE_LOOKUP_ERROR: "権限情報の取得に失敗しました",
}));

function signIn(roles: { admin?: boolean; tier7?: boolean }) {
  vi.mocked(resolveAuthWithRoles).mockResolvedValue({
    ok: true,
    context: { userId: "user-1", profileId: "user-1" },
    access: {
      ...buildRoleAccess([]),
      isAdmin: roles.admin ?? false,
      isTier7: roles.tier7 ?? false,
    },
  } as unknown as Awaited<ReturnType<typeof resolveAuthWithRoles>>);
}

beforeEach(() => {
  vi.mocked(resolveAuthWithRoles).mockReset();
});

describe("throwMonitoringCheckError", () => {
  it("throws a fixed message for an admin", async () => {
    signIn({ admin: true });

    await expect(throwMonitoringCheckError()).rejects.toThrow(
      "Sentry monitoring check (server action)",
    );
  });

  it("refuses a signed-in non-admin without throwing", async () => {
    signIn({ admin: false });

    await expect(throwMonitoringCheckError()).resolves.toEqual({
      error: "管理者権限が必要です",
    });
  });

  it("refuses a tier 7 account even if it carries the admin flag", async () => {
    signIn({ admin: true, tier7: true });

    await expect(throwMonitoringCheckError()).resolves.toEqual({
      error: "管理者権限が必要です",
    });
  });

  it("returns the authentication error when not signed in", async () => {
    vi.mocked(resolveAuthWithRoles).mockResolvedValue({
      ok: false,
      error: "認証が必要です",
    });

    await expect(throwMonitoringCheckError()).resolves.toEqual({
      error: "認証が必要です",
    });
  });

  it("returns the role lookup error when roles cannot be read", async () => {
    vi.mocked(resolveAuthWithRoles).mockResolvedValue({
      ok: false,
      error: ROLE_LOOKUP_ERROR,
    });

    await expect(throwMonitoringCheckError()).resolves.toEqual({
      error: ROLE_LOOKUP_ERROR,
    });
  });
});
