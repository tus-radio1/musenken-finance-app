import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  createSupabaseMock,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const TARGET_ID = "22222222-2222-4222-8222-222222222222";
const NEW_USER_ID = "33333333-3333-4333-8333-333333333333";
const NOW = new Date("2026-12-03T03:00:00.000Z");

let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;
let passwordAuditError: { message: string } | null;

const { verifyAdmin, verifyManageMembersPermission, resetCheck } = vi.hoisted(() => ({
  verifyAdmin: vi.fn(),
  verifyManageMembersPermission: vi.fn(),
  resetCheck: vi.fn(),
}));

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/client-ip", () => ({ getClientIp: vi.fn(async () => "203.0.113.1") }));
vi.mock("@/lib/rate-limit", () => ({ passwordResetRateLimiter: { check: resetCheck } }));
vi.mock("@/lib/auth/permissions", () => ({ verifyAdmin, verifyManageMembersPermission }));
vi.mock("@/utils/supabase/server", () => ({
  createClient: vi.fn(async () => userDb.client),
  createAdminClient: vi.fn(() => adminDb.client),
}));
vi.mock("@/lib/auth/context", () => {
  const context = () => ({
    supabase: userDb.client,
    user: { id: ACTOR_ID },
    userId: ACTOR_ID,
    profileId: ACTOR_ID,
    studentNumber: null,
  });
  return {
    resolveAuthContext: vi.fn(async () => ({ ok: true, context: context() })),
    resolveAuthWithRoles: vi.fn(),
  };
});

const { addMember, resetPasswordMember } = await import(
  "@/app/(authenticated)/members/manage/actions"
);

function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "audit_member_password_reset_request" && call.op === "rpc") {
    return { data: "55555555-5555-4555-8555-555555555555", error: passwordAuditError };
  }
  if (call.table === "initialize_member" && call.op === "rpc") {
    return { data: NEW_USER_ID, error: null };
  }
  if (call.table === "roles" && call.op === "select") {
    return { data: { id: "44444444-4444-4444-8444-444444444444" }, error: null };
  }
  return { data: null, error: null };
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(NOW);
  vi.spyOn(console, "error").mockImplementation(() => {});
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);
  passwordAuditError = null;
  verifyAdmin.mockResolvedValue({ ok: true });
  verifyManageMembersPermission.mockResolvedValue({ ok: true });
  resetCheck.mockResolvedValue({ success: true, remaining: 2, resetAt: NOW.getTime() + 900_000 });
});

afterEach(() => {
  vi.useRealTimers();
  vi.clearAllMocks();
});

describe("addMember password flags", () => {
  it("creates the user with the initial password, a forced change and a 14-day expiry", async () => {
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: { id: NEW_USER_ID } },
      error: null,
    } as never);

    const result = await addMember({ name: "新入部員", student_number: "4625001", grade: 1 });

    expect(result).toEqual({
      success: true,
      userId: NEW_USER_ID,
      initialPassword: "25rc4625001",
      passwordExpiresAt: "2026-12-17T03:00:00.000Z",
    });
    expect(adminDb.authAdmin.createUser).toHaveBeenCalledWith(
      expect.objectContaining({
        email: "4625001@ed.tus.ac.jp",
        password: "25rc4625001",
        app_metadata: expect.objectContaining({
          must_change_password: true,
          temp_password_expires_at: "2026-12-17T03:00:00.000Z",
          audit_member_provisioning: {
            actor_id: ACTOR_ID,
            name: "新入部員",
            student_number: "4625001",
            grade: 1,
          },
        }),
      }),
    );
    expect(userDb.client.rpc).toHaveBeenCalledWith("initialize_member", {
      p_user_id: NEW_USER_ID,
      p_name: "新入部員",
      p_student_number: "4625001",
      p_grade: 1,
    });
  });

  it("does not create a user without the manage-members permission", async () => {
    verifyManageMembersPermission.mockResolvedValue({ ok: false, error: "権限がありません" });

    const result = await addMember({ name: "新入部員", student_number: "4625001", grade: 1 });

    expect(result).toEqual({ error: "権限がありません" });
    expect(adminDb.authAdmin.createUser).not.toHaveBeenCalled();
  });
});

describe("resetPasswordMember password flags", () => {
  it("sets the new password and a 7-day forced change in a single Auth update", async () => {
    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toMatchObject({
      success: true,
      passwordExpiresAt: "2026-12-10T03:00:00.000Z",
    });
    const newPassword = (result as { newPassword: string }).newPassword;
    expect(newPassword).toHaveLength(16);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(1);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledWith(TARGET_ID, {
      password: newPassword,
      app_metadata: {
        must_change_password: true,
        temp_password_expires_at: "2026-12-10T03:00:00.000Z",
      },
    });
    expect(userDb.client.rpc).toHaveBeenCalledWith(
      "audit_member_password_reset_request",
      { p_user_id: TARGET_ID },
    );
    expect(userDb.client.rpc.mock.invocationCallOrder[0]).toBeLessThan(
      adminDb.authAdmin.updateUserById.mock.invocationCallOrder[0],
    );
    expect(userDb.calls.filter((call) => call.table === "audit_member_password_reset_request"))
      .toEqual([expect.objectContaining({ payload: { p_user_id: TARGET_ID } })]);
  });

  it("fails closed when the request audit RPC fails", async () => {
    passwordAuditError = { message: "audit unavailable" };

    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toEqual({
      error: "パスワードリセットの監査記録に失敗しました。時間をおいて再試行してください",
    });
    expect(userDb.client.rpc).toHaveBeenCalledTimes(1);
    expect(userDb.client.rpc).toHaveBeenCalledWith(
      "audit_member_password_reset_request",
      { p_user_id: TARGET_ID },
    );
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("does not return a password when the Auth update fails", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValue({
      data: {},
      error: { message: "boom" },
    } as never);

    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toEqual({ error: "パスワードリセットに失敗しました" });
    expect(userDb.client.rpc).toHaveBeenCalledTimes(1);
  });

  it("refuses to reset the actor's own password (it would revoke the actor's session)", async () => {
    const result = await resetPasswordMember(ACTOR_ID);

    expect(result).toEqual({ error: "自分のパスワードは設定画面から変更してください" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("rejects non-admin actors before touching Auth", async () => {
    verifyAdmin.mockResolvedValue({ ok: false, error: "管理者権限が必要です" });

    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toEqual({ error: "管理者権限が必要です" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("rejects invalid target input before auditing or calling Auth", async () => {
    const result = await resetPasswordMember("not-a-uuid");

    expect(result).toEqual({ error: "入力データが不正です" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("rejects rate-limited requests before auditing or calling Auth", async () => {
    resetCheck.mockResolvedValueOnce({ success: false, remaining: 0, resetAt: NOW.getTime() + 60_000 });

    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toHaveProperty("error");
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });
});
