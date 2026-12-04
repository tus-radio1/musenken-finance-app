import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  createSupabaseMock,
  writesTo,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const ADMIN_ID = "22222222-2222-4222-8222-222222222222";
const NEW_USER_ID = "33333333-3333-4333-8333-333333333333";
const PROVISIONAL_ROLE_ID = "44444444-4444-4444-8444-444444444444";

const { resolveAuthContextMock, resolveAuthWithRolesMock, verifyAdminMock, verifyManageMembersPermissionMock } = vi.hoisted(() => ({
  resolveAuthContextMock: vi.fn(),
  resolveAuthWithRolesMock: vi.fn(),
  verifyAdminMock: vi.fn(),
  verifyManageMembersPermissionMock: vi.fn(),
}));

type Actor = "accounting" | "admin";

let actor: Actor;
let profileUpsertError: unknown | null;
let provisionalRole: { id: string } | null;
let provisionalRoleError: unknown | null;
let roleInsertError: unknown | null;
let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "profiles" && call.op === "upsert") {
    return { data: null, error: profileUpsertError };
  }
  if (call.table === "roles" && call.op === "select") {
    return { data: provisionalRole, error: provisionalRoleError };
  }
  if (call.table === "user_roles" && call.op === "insert") {
    return { data: null, error: roleInsertError };
  }
  return { data: null, error: null };
}

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/utils/supabase/server", () => ({
  createAdminClient: vi.fn(() => adminDb.client),
}));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthContext: resolveAuthContextMock,
  resolveAuthWithRoles: resolveAuthWithRolesMock,
}));
vi.mock("@/lib/auth/permissions", () => ({
  verifyAdmin: verifyAdminMock,
  verifyManageMembersPermission: verifyManageMembersPermissionMock,
}));

const { addMember } = await import("@/app/(authenticated)/members/manage/actions");
const { revalidatePath } = await import("next/cache");

const VALID_MEMBER = { name: "新入部員", student_number: "4625001", grade: 1 };
const PROFILE_ERROR = "プロフィール作成に失敗しました";
const ROLE_ERROR = "ロールの付与に失敗しました";

function mockAuthUserCreation(): void {
  adminDb.authAdmin.createUser.mockResolvedValue({
    data: { user: { id: NEW_USER_ID } },
    error: null,
  } as never);
}

function profileWrites(): QueryCall[] {
  return writesTo(adminDb.calls, "profiles");
}

function roleWrites(): QueryCall[] {
  return writesTo(adminDb.calls, "user_roles");
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, "error").mockImplementation(() => {});
  actor = "accounting";
  profileUpsertError = null;
  provisionalRole = { id: PROVISIONAL_ROLE_ID };
  provisionalRoleError = null;
  roleInsertError = null;
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);

  resolveAuthContextMock.mockImplementation(async () => {
    const userId = actor === "admin" ? ADMIN_ID : ACTOR_ID;
    const context = {
      supabase: userDb.client,
      user: { id: userId },
      userId,
      profileId: userId,
      studentNumber: null,
    };
    return { ok: true, context };
  });
  resolveAuthWithRolesMock.mockResolvedValue({ ok: false, error: "権限がありません" });
  verifyAdminMock.mockResolvedValue({ ok: false, error: "管理者権限が必要です" });
  verifyManageMembersPermissionMock.mockResolvedValue({ ok: true });
  mockAuthUserCreation();
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("addMember", () => {
  it("lets an accounting manager create a member through the admin client", async () => {
    const result = await addMember(VALID_MEMBER);

    expect(result).toMatchObject({
      success: true,
      userId: NEW_USER_ID,
      initialPassword: expect.any(String),
    });
    expect(profileWrites()).toHaveLength(1);
    expect(profileWrites()[0].op).toBe("upsert");
    expect(roleWrites()).toHaveLength(1);
    expect(roleWrites()[0].payload).toEqual({
      user_id: NEW_USER_ID,
      role_id: PROVISIONAL_ROLE_ID,
    });
    expect(adminDb.calls).toContainEqual(
      expect.objectContaining({ table: "roles", op: "select" }),
    );
    expect(userDb.calls).toHaveLength(0);
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
    expect(revalidatePath).toHaveBeenCalledWith("/members/manage");
    expect(revalidatePath).toHaveBeenCalledWith("/members");
  });

  it("lets an admin create a member", async () => {
    actor = "admin";

    const result = await addMember(VALID_MEMBER);

    expect(result).toMatchObject({ success: true, userId: NEW_USER_ID });
    expect(profileWrites()).toHaveLength(1);
    expect(roleWrites()).toHaveLength(1);
    expect(userDb.calls).toHaveLength(0);
  });

  it("does not create an Auth user when member management is denied", async () => {
    verifyManageMembersPermissionMock.mockResolvedValue({
      ok: false,
      error: "権限がありません",
    });

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: "権限がありません" });
    expect(adminDb.authAdmin.createUser).not.toHaveBeenCalled();
    expect(adminDb.calls).toHaveLength(0);
  });

  it("rejects invalid input without creating anything", async () => {
    const result = await addMember({ ...VALID_MEMBER, grade: 0 });

    expect(result).toEqual({ error: "入力データが不正です" });
    expect(resolveAuthContextMock).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.createUser).not.toHaveBeenCalled();
    expect(adminDb.calls).toHaveLength(0);
  });

  it("returns the duplicate student number error without rolling back", async () => {
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: null },
      error: { code: "email_exists", message: "already exists" },
    } as never);

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: "この学籍番号はすでに登録されています" });
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
    expect(adminDb.calls).toHaveLength(0);
  });

  it("rolls back the Auth user when profile upsert fails", async () => {
    profileUpsertError = { message: "profile write failed" };

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: PROFILE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(roleWrites()).toHaveLength(0);
    expect(userDb.calls).toHaveLength(0);
  });

  it("rolls back the Auth user when the provisional role is missing", async () => {
    provisionalRole = null;
    provisionalRoleError = { message: "No rows found" };

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: ROLE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(roleWrites()).toHaveLength(0);
    expect(userDb.calls).toHaveLength(0);
  });

  it("rolls back the Auth user when provisional role assignment fails", async () => {
    roleInsertError = { message: "role insert failed" };

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: ROLE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(roleWrites()).toHaveLength(1);
    expect(userDb.calls).toHaveLength(0);
  });

  it("returns the profile error and logs a marker when rollback fails", async () => {
    profileUpsertError = { message: "profile write failed" };
    adminDb.authAdmin.deleteUser.mockResolvedValue({
      data: {},
      error: { message: "delete failed" },
    } as never);

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: PROFILE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(console.error).toHaveBeenCalledWith(
      "[addMember] rollback failed",
      expect.objectContaining({ userId: NEW_USER_ID }),
    );
  });
});
