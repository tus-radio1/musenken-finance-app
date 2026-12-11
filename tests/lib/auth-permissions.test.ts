import { beforeEach, describe, expect, it, vi } from "vitest";
import type { AuthContext } from "@/lib/auth/types";
import { buildRoleAccess } from "@/lib/roles/parse";
import type { RoleAssignment } from "@/lib/roles/types";

// Only the role lookup is replaced. The role predicates and the context module
// (for ROLE_LOOKUP_ERROR) stay real, so these tests exercise the actual gates.
const { getUserRoleAccess } = vi.hoisted(() => ({ getUserRoleAccess: vi.fn() }));

vi.mock("server-only", () => ({}));
vi.mock("@/utils/supabase/server", () => ({ createClient: vi.fn() }));
vi.mock("@/lib/roles/access", () => ({
  getUserRoleAccess,
  requireRoleAccess: vi.fn(),
}));

const {
  verifyAdmin,
  verifyManageMembersPermission,
  verifyClubTransactionPermission,
} = await import("@/lib/auth/permissions");
const { ROLE_LOOKUP_ERROR } = await import("@/lib/auth/context");

const AUTH = { profileId: "profile-1" } as unknown as AuthContext;

const ADMIN_DENIED_ERROR = "管理者権限が必要です";
const MEMBERS_DENIED_ERROR = "権限がありません";

function role(name: string, type = "general"): RoleAssignment {
  return { name, type, accountingGroupId: null };
}

const ADMIN = buildRoleAccess([role("Local Admin", "admin")]);
const ACCOUNTING = buildRoleAccess([role("会計", "accounting")]);
const VICE_CHAIR = buildRoleAccess([role("副部長")]);
const GENERAL_MEMBER = buildRoleAccess([role("部員")]);
const PROVISIONAL_ADMIN = buildRoleAccess([
  role("Local Admin", "admin"),
  role("仮部員"),
]);

beforeEach(() => {
  vi.clearAllMocks();
  getUserRoleAccess.mockResolvedValue({ ok: true, access: GENERAL_MEMBER });
});

describe("verifyAdmin", () => {
  it("allows a global admin", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access: ADMIN });

    const result = await verifyAdmin(AUTH);

    expect(result).toEqual({ ok: true });
    expect(getUserRoleAccess).toHaveBeenCalledWith(AUTH);
  });

  it.each([
    ["会計", ACCOUNTING],
    ["副部長", VICE_CHAIR],
    ["a general member", GENERAL_MEMBER],
  ])("denies %s", async (_label, access) => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access });

    const result = await verifyAdmin(AUTH);

    expect(result).toEqual({ ok: false, error: ADMIN_DENIED_ERROR });
  });

  it("denies an admin who also holds a Tier 7 role (Tier 7 overrides)", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access: PROVISIONAL_ADMIN });

    const result = await verifyAdmin(AUTH);

    expect(result).toEqual({ ok: false, error: ADMIN_DENIED_ERROR });
  });

  it("fails closed with the lookup error when the role lookup fails", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: false });

    const result = await verifyAdmin(AUTH);

    expect(result).toEqual({ ok: false, error: ROLE_LOOKUP_ERROR });
  });

  it("uses pre-fetched access without querying the roles again", async () => {
    const allowed = await verifyAdmin(AUTH, ADMIN);
    const denied = await verifyAdmin(AUTH, ACCOUNTING);

    expect(allowed).toEqual({ ok: true });
    expect(denied).toEqual({ ok: false, error: ADMIN_DENIED_ERROR });
    expect(getUserRoleAccess).not.toHaveBeenCalled();
  });
});

describe("verifyManageMembersPermission", () => {
  it.each([
    ["a global admin", ADMIN],
    ["会計", ACCOUNTING],
    ["副部長", VICE_CHAIR],
  ])("allows %s", async (_label, access) => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access });

    const result = await verifyManageMembersPermission(AUTH);

    expect(result).toEqual({ ok: true });
  });

  it("denies a general member", async () => {
    const result = await verifyManageMembersPermission(AUTH);

    expect(result).toEqual({ ok: false, error: MEMBERS_DENIED_ERROR });
  });

  it("denies a manager who also holds a Tier 7 role", async () => {
    const access = buildRoleAccess([role("会計", "accounting"), role("OB")]);

    const result = await verifyManageMembersPermission(AUTH, access);

    expect(result).toEqual({ ok: false, error: MEMBERS_DENIED_ERROR });
  });

  it("fails closed with the lookup error when the role lookup fails", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: false });

    const result = await verifyManageMembersPermission(AUTH);

    expect(result).toEqual({ ok: false, error: ROLE_LOOKUP_ERROR });
  });

  it("uses pre-fetched access without querying the roles again", async () => {
    const allowed = await verifyManageMembersPermission(AUTH, ACCOUNTING);
    const denied = await verifyManageMembersPermission(AUTH, GENERAL_MEMBER);

    expect(allowed).toEqual({ ok: true });
    expect(denied).toEqual({ ok: false, error: MEMBERS_DENIED_ERROR });
    expect(getUserRoleAccess).not.toHaveBeenCalled();
  });
});

// Unused by any caller today (the plan keeps it untouched), so only the lookup
// failure is pinned: it must stay fail-closed if it is ever wired up.
describe("verifyClubTransactionPermission", () => {
  it("fails closed with the lookup error when the role lookup fails", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: false });

    const result = await verifyClubTransactionPermission(AUTH);

    expect(result).toEqual({ ok: false, error: ROLE_LOOKUP_ERROR });
  });
});
