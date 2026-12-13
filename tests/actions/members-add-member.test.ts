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

const { resolveAuthContextMock, resolveAuthWithRolesMock, verifyAdminMock, verifyManageMembersPermissionMock } = vi.hoisted(() => ({
  resolveAuthContextMock: vi.fn(),
  resolveAuthWithRolesMock: vi.fn(),
  verifyAdminMock: vi.fn(),
  verifyManageMembersPermissionMock: vi.fn(),
}));

type Actor = "accounting" | "admin";

let actor: Actor;
let initializeError: { code: string; message: string } | null;
let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "initialize_member" && call.op === "rpc") {
    return { data: initializeError ? null : NEW_USER_ID, error: initializeError };
  }
  return { data: null, error: null };
}

vi.mock("server-only", () => ({}));
vi.mock("@sentry/nextjs", () => ({ captureException: vi.fn() }));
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
const { captureException } = await import("@sentry/nextjs");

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
  initializeError = null;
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
  it("lets an accounting manager initialize a member through the operator JWT", async () => {
    const result = await addMember(VALID_MEMBER);

    expect(result).toMatchObject({
      success: true,
      userId: NEW_USER_ID,
      initialPassword: expect.any(String),
    });
    expect(userDb.calls).toContainEqual(expect.objectContaining({
      table: "initialize_member",
      op: "rpc",
      payload: {
        p_user_id: NEW_USER_ID,
        p_name: VALID_MEMBER.name,
        p_student_number: VALID_MEMBER.student_number,
        p_grade: VALID_MEMBER.grade,
      },
    }));
    expect(adminDb.authAdmin.createUser).toHaveBeenCalledWith(expect.objectContaining({
      app_metadata: expect.objectContaining({
        audit_member_provisioning: {
          actor_id: ACTOR_ID,
          name: VALID_MEMBER.name,
          student_number: VALID_MEMBER.student_number,
          grade: VALID_MEMBER.grade,
        },
      }),
    }));
    expect(profileWrites()).toHaveLength(0);
    expect(roleWrites()).toHaveLength(0);
    expect(adminDb.calls).toHaveLength(0);
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
    expect(revalidatePath).toHaveBeenCalledWith("/members/manage");
    expect(revalidatePath).toHaveBeenCalledWith("/members");
  });

  it("lets an admin create a member", async () => {
    actor = "admin";

    const result = await addMember(VALID_MEMBER);

    expect(result).toMatchObject({ success: true, userId: NEW_USER_ID });
    expect(userDb.calls).toHaveLength(1);
    expect(userDb.calls[0].table).toBe("initialize_member");
  });

  it("binds the unsanitized name in protected provisioning metadata", async () => {
    const member = { ...VALID_MEMBER, name: "新入😀" };
    await addMember(member);

    expect(adminDb.authAdmin.createUser).toHaveBeenCalledWith(expect.objectContaining({
      app_metadata: expect.objectContaining({
        audit_member_provisioning: expect.objectContaining({ name: "新入😀" }),
      }),
      user_metadata: expect.objectContaining({ name: "新入[U+1F600]" }),
    }));
    expect(userDb.client.rpc).toHaveBeenCalledWith("initialize_member", expect.objectContaining({
      p_name: "新入😀",
    }));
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

  it("does not report a duplicate student number to Sentry", async () => {
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: null },
      error: { code: "email_exists", message: "already exists" },
    } as never);

    await addMember(VALID_MEMBER);

    expect(captureException).not.toHaveBeenCalled();
  });

  it("reports an unexpected Auth user creation failure to Sentry", async () => {
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: null },
      error: { code: "unexpected_failure", message: "auth down" },
    } as never);

    await addMember(VALID_MEMBER);

    expect(captureException).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({ message: "addMember createUser: unexpected_failure auth down" }),
      { tags: { error_context: "addMember createUser" } },
    );
  });

  it("reports an initialization failure and a failed rollback to Sentry", async () => {
    initializeError = { code: "23505", message: "profile write failed" };
    adminDb.authAdmin.deleteUser.mockResolvedValue({
      data: {},
      error: { message: "delete failed" },
    } as never);

    await addMember(VALID_MEMBER);

    const contexts = vi.mocked(captureException).mock.calls.map(([, hint]) => (hint as { tags: { error_context: string } }).tags.error_context);
    expect(contexts).toEqual(["addMember Member initialization error", "addMember rollback failed"]);
  });

  it("rolls back the Auth user when the atomic initialization RPC fails", async () => {
    initializeError = { code: "23505", message: "profile write failed" };

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: PROFILE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(roleWrites()).toHaveLength(0);
    expect(profileWrites()).toHaveLength(0);
    expect(userDb.calls.filter((call) => call.op === "rpc")).toHaveLength(1);
  });

  it("rolls back the Auth user when the provisional role is missing", async () => {
    initializeError = { code: "P0002", message: "No matching provisional role" };

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: ROLE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(roleWrites()).toHaveLength(0);
    expect(profileWrites()).toHaveLength(0);
    expect(userDb.calls.filter((call) => call.op === "rpc")).toHaveLength(1);
  });

  it("does not report a missing provisional role (P0002) to Sentry", async () => {
    initializeError = { code: "P0002", message: "No matching provisional role" };

    await addMember(VALID_MEMBER);

    expect(captureException).not.toHaveBeenCalled();
  });

  it("rolls back the Auth user when provisional-role insertion fails inside the RPC", async () => {
    initializeError = { code: "P0001", message: "provisional role assignment insert failed" };

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: PROFILE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(roleWrites()).toHaveLength(0);
    expect(profileWrites()).toHaveLength(0);
    expect(userDb.calls).toContainEqual(expect.objectContaining({
      table: "initialize_member",
      op: "rpc",
      payload: expect.objectContaining({ p_user_id: NEW_USER_ID }),
    }));
  });

  it("returns the profile error and logs a marker when rollback fails", async () => {
    initializeError = { code: "23505", message: "profile write failed" };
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

  it("returns the profile error and logs a marker when the rollback itself throws", async () => {
    initializeError = { code: "23505", message: "profile write failed" };
    adminDb.authAdmin.deleteUser.mockRejectedValue(new Error("network down"));

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: PROFILE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(console.error).toHaveBeenCalledWith(
      "[addMember] rollback failed",
      expect.objectContaining({ userId: NEW_USER_ID }),
    );
  });

  it("rolls back when the RPC returns a different user id without an error", async () => {
    userDb.client.rpc.mockResolvedValueOnce({
      data: "99999999-9999-4999-8999-999999999999",
      error: null,
    });

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: PROFILE_ERROR });
    expect(adminDb.authAdmin.deleteUser).toHaveBeenCalledWith(NEW_USER_ID);
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("returns a generic error without calling the RPC when Auth user creation fails", async () => {
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: null },
      error: { code: "unexpected_failure", message: "auth down" },
    } as never);

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: "ユーザー作成に失敗しました" });
    expect(userDb.calls).toHaveLength(0);
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("treats a missing user in the Auth response as a creation failure", async () => {
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: null },
      error: null,
    } as never);

    const result = await addMember(VALID_MEMBER);

    expect(result).toEqual({ error: "ユーザー作成に失敗しました" });
    expect(userDb.calls).toHaveLength(0);
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });

  it("does not create an Auth user for a student number of the wrong length", async () => {
    const result = await addMember({ ...VALID_MEMBER, student_number: "462500" });

    expect(result).toEqual({ error: "入力データが不正です" });
    expect(adminDb.authAdmin.createUser).not.toHaveBeenCalled();
  });
});
