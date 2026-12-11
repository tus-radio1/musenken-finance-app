import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import type { RoleAssignment } from "@/lib/roles/types";
import { createSupabaseMock } from "../helpers/supabase-mock";

// Guard-order table for every privileged member Action: invalid input,
// unauthenticated session, pending password change, role-lookup failure and
// permission denial must all stop the Action before any write. Only the
// Supabase clients and the role lookup are replaced; resolveAuth*, the
// permission helpers and the role predicates are the real code, so a gate that
// is removed or loosened fails here (the BUG-01 class).

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const TARGET_ID = "22222222-2222-4222-8222-222222222222";
const ROLE_ID = "33333333-3333-4333-8333-333333333333";

const INVALID_INPUT_ERROR = "入力データが不正です";
const AUTH_REQUIRED_ERROR = "認証が必要です";
const PASSWORD_CHANGE_REQUIRED_ERROR =
  "パスワードの変更が必要です。設定画面でパスワードを変更してください";
const ROLE_LOOKUP_ERROR = "権限情報の取得に失敗しました";
const MEMBERS_DENIED_ERROR = "権限がありません";
const ADMIN_DENIED_ERROR = "管理者権限が必要です";

const { getUser, getUserRoleAccess, rateLimitCheck } = vi.hoisted(() => ({
  getUser: vi.fn(),
  getUserRoleAccess: vi.fn(),
  rateLimitCheck: vi.fn(),
}));

let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/client-ip", () => ({ getClientIp: vi.fn(async () => "203.0.113.1") }));
vi.mock("@/lib/rate-limit", () => ({ passwordResetRateLimiter: { check: rateLimitCheck } }));
vi.mock("@/lib/roles/access", () => ({ getUserRoleAccess, requireRoleAccess: vi.fn() }));
vi.mock("@/utils/supabase/server", () => ({
  createClient: vi.fn(async () => userDb.client),
  createAdminClient: vi.fn(() => adminDb.client),
}));

const { addMember, updateMember, retireMember, deleteMember, resetPasswordMember } =
  await import("@/app/(authenticated)/members/manage/actions");

type GuardedAction = {
  name: string;
  // Error returned to a signed-in user who lacks the required permission.
  deniedError: string;
  call: () => Promise<unknown>;
  callWithInvalidInput: () => Promise<unknown>;
};

const VALID_NEW_MEMBER = { name: "新入部員", student_number: "4625001", grade: 1 };
const VALID_UPDATE = { ...VALID_NEW_MEMBER, role_ids: [ROLE_ID] };

const ACTIONS: GuardedAction[] = [
  {
    name: "addMember",
    deniedError: MEMBERS_DENIED_ERROR,
    call: () => addMember(VALID_NEW_MEMBER),
    callWithInvalidInput: () => addMember({ ...VALID_NEW_MEMBER, grade: 0 }),
  },
  {
    name: "updateMember",
    deniedError: MEMBERS_DENIED_ERROR,
    call: () => updateMember(TARGET_ID, VALID_UPDATE),
    callWithInvalidInput: () => updateMember("not-a-uuid", VALID_UPDATE),
  },
  {
    name: "retireMember",
    deniedError: MEMBERS_DENIED_ERROR,
    call: () => retireMember(TARGET_ID),
    callWithInvalidInput: () => retireMember("not-a-uuid"),
  },
  {
    name: "deleteMember",
    deniedError: MEMBERS_DENIED_ERROR,
    call: () => deleteMember(TARGET_ID),
    callWithInvalidInput: () => deleteMember("not-a-uuid"),
  },
  {
    name: "resetPasswordMember",
    deniedError: ADMIN_DENIED_ERROR,
    call: () => resetPasswordMember(TARGET_ID),
    callWithInvalidInput: () => resetPasswordMember("not-a-uuid"),
  },
];

function role(name: string, type = "general"): RoleAssignment {
  return { name, type, accountingGroupId: null };
}

const ADMIN_ACCESS = buildRoleAccess([role("Local Admin", "admin")]);
const ACCOUNTING_ACCESS = buildRoleAccess([role("会計", "accounting")]);
const GENERAL_MEMBER_ACCESS = buildRoleAccess([role("部員")]);
const PROVISIONAL_ACCESS = buildRoleAccess([role("仮部員")]);

function signedInUser(appMetadata: Record<string, unknown> = {}) {
  return {
    id: ACTOR_ID,
    email: "4625002@ed.tus.ac.jp",
    user_metadata: { student_number: "4625002" },
    app_metadata: { provider: "email", ...appMetadata },
  };
}

function expectNoSideEffects(): void {
  expect(adminDb.calls).toHaveLength(0);
  expect(userDb.calls).toHaveLength(0);
  expect(adminDb.authAdmin.createUser).not.toHaveBeenCalled();
  expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, "error").mockImplementation(() => {});
  userDb = createSupabaseMock(() => ({}));
  adminDb = createSupabaseMock(() => ({}));
  Object.assign(userDb.client.auth, { getUser });
  getUser.mockResolvedValue({ data: { user: signedInUser() }, error: null });
  getUserRoleAccess.mockResolvedValue({ ok: true, access: GENERAL_MEMBER_ACCESS });
  rateLimitCheck.mockResolvedValue({ success: true, remaining: 2, resetAt: Date.now() });
});

describe.each(ACTIONS)("$name guards", (action) => {
  it("rejects invalid input before resolving the session", async () => {
    const result = await action.callWithInvalidInput();

    expect(result).toEqual({ error: INVALID_INPUT_ERROR });
    expect(getUser).not.toHaveBeenCalled();
    expect(rateLimitCheck).not.toHaveBeenCalled();
    expectNoSideEffects();
  });

  it("rejects an unauthenticated session before any role lookup or write", async () => {
    getUser.mockResolvedValue({ data: { user: null }, error: null });

    const result = await action.call();

    expect(result).toEqual({ error: AUTH_REQUIRED_ERROR });
    expect(getUserRoleAccess).not.toHaveBeenCalled();
    expectNoSideEffects();
  });

  it("rejects a session that still has to change a temporary password", async () => {
    getUser.mockResolvedValue({
      data: {
        user: signedInUser({
          must_change_password: true,
          temp_password_expires_at: "2999-01-01T00:00:00.000Z",
        }),
      },
      error: null,
    });

    const result = await action.call();

    expect(result).toEqual({ error: PASSWORD_CHANGE_REQUIRED_ERROR });
    expect(getUserRoleAccess).not.toHaveBeenCalled();
    expectNoSideEffects();
  });

  it("fails closed when the role lookup fails", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: false });

    const result = await action.call();

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNoSideEffects();
  });

  it.each([
    ["a general member", GENERAL_MEMBER_ACCESS],
    ["a provisional member", PROVISIONAL_ACCESS],
  ])("denies %s", async (_label, access) => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access });

    const result = await action.call();

    expect(result).toEqual({ error: action.deniedError });
    expectNoSideEffects();
  });
});

describe("resetPasswordMember admin-only gate", () => {
  it("denies 会計, who may manage members but may not reset passwords", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access: ACCOUNTING_ACCESS });

    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toEqual({ error: ADMIN_DENIED_ERROR });
    expectNoSideEffects();
  });
});

// Positive controls: the same harness lets the permitted role through, so the
// denials above are caused by the role and not by a broken mock setup.
describe("guard harness positive controls", () => {
  it("lets 会計 past the addMember guard", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access: ACCOUNTING_ACCESS });
    adminDb.authAdmin.createUser.mockResolvedValue({
      data: { user: { id: TARGET_ID } },
      error: null,
    } as never);
    userDb.client.rpc.mockResolvedValue({ data: TARGET_ID, error: null });

    const result = await addMember(VALID_NEW_MEMBER);

    expect(result).toMatchObject({ success: true, userId: TARGET_ID });
    expect(adminDb.authAdmin.createUser).toHaveBeenCalledTimes(1);
  });

  it("lets a global admin past the resetPasswordMember guard", async () => {
    getUserRoleAccess.mockResolvedValue({ ok: true, access: ADMIN_ACCESS });
    userDb.client.rpc.mockResolvedValue({ data: "audit-id", error: null });

    const result = await resetPasswordMember(TARGET_ID);

    expect(result).toMatchObject({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(1);
  });
});
