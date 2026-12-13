import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  createSupabaseMock,
  eqValue,
  writesTo,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const TARGET_ID = "22222222-2222-4222-8222-222222222222";
const OTHER_ID = "99999999-9999-4999-8999-999999999999";

const ADMIN_ROLE_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const VICE_CHAIR_ROLE_ID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const PROVISIONAL_ROLE_ID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const ALUMNI_ROLE_ID = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const UNKNOWN_ROLE_ID = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee";
const ACCOUNTING_ROLE_ID = "ffffffff-ffff-4fff-8fff-ffffffffffff";
const CHAIR_ROLE_ID = "12121212-1212-4121-8121-121212121212";
const GROUP_LEADER_ROLE_ID = "34343434-3434-4343-8343-343434343434";
const GROUP_GENERAL_ROLE_ID = "56565656-5656-4565-8565-565656565656";
const FUTURE_TYPE_ROLE_ID = "78787878-7878-4787-8787-787878787878";
const GROUP_ID = "90909090-9090-4909-8909-909090909090";

const ROLES = [
  { id: ADMIN_ROLE_ID, name: "Local Admin", type: "admin", accounting_group_id: null },
  { id: VICE_CHAIR_ROLE_ID, name: "副部長", type: "general", accounting_group_id: null },
  { id: CHAIR_ROLE_ID, name: "部長", type: "general", accounting_group_id: null },
  { id: ACCOUNTING_ROLE_ID, name: "会計", type: "accounting", accounting_group_id: null },
  { id: PROVISIONAL_ROLE_ID, name: "仮部員", type: "general", accounting_group_id: null },
  { id: ALUMNI_ROLE_ID, name: "OB・OG", type: "general", accounting_group_id: null },
  { id: GROUP_LEADER_ROLE_ID, name: "leader", type: "leader", accounting_group_id: GROUP_ID },
  { id: GROUP_GENERAL_ROLE_ID, name: "general", type: "general", accounting_group_id: GROUP_ID },
  { id: FUTURE_TYPE_ROLE_ID, name: "監査", type: "auditor", accounting_group_id: null },
];

const PROTECTED_ROLE_ERROR = "このロールの変更には管理者権限が必要です";
const PROTECTED_TARGET_ERROR = "この部員の操作には管理者権限が必要です";

type Actor = "manager" | "admin" | "member";

const ACTOR_ROLE_IDS: Record<Actor, string[]> = {
  manager: [VICE_CHAIR_ROLE_ID],
  admin: [ADMIN_ROLE_ID],
  member: [PROVISIONAL_ROLE_ID],
};

function roleById(id: string) {
  return ROLES.find((r) => r.id === id);
}

function roleRowsFor(roleIds: string[]) {
  return roleIds.map((id) => {
    const role = roleById(id)!;
    return {
      role_id: id,
      roles: {
        name: role.name,
        type: role.type,
        accounting_group_id: role.accounting_group_id,
      },
    };
  });
}

function accessFor(actor: Actor) {
  const roles = ACTOR_ROLE_IDS[actor].map((id) => {
    const role = roleById(id)!;
    return {
      name: role.name,
      type: role.type,
      accountingGroupId: role.accounting_group_id,
    };
  });
  const isAdmin = actor === "admin";
  return {
    roles,
    isTier7: actor === "member",
    isAdmin,
    hasAccountingRole: false,
    canManageMembers: actor !== "member",
    groupRoleTypes: {},
  };
}

// Simulated DB state: role assignments per user.
let assignments: Record<string, string[]>;
let actor: Actor;
// Rows a profiles UPDATE reports back (RLS can filter to []).
let profileUpdateRows: Array<{ id: string }>;
let updateRpcError: { code: string; message: string; details?: string } | null;
let retireRpcError: { code: string; message: string } | null;
// Auth login email of the target (null = no email) and profile pre-check state.
let authEmail: string | null;
let targetProfile: { id: string; deleted_at: string | null } | null;
let takenBy: boolean;
let profileSelectError: { message: string } | null;
// Error for the second profiles query (student number holder lookup) only.
let holderLookupError: { message: string } | null;
let getUserById: ReturnType<typeof vi.fn>;
// Read failures / overrides for the role lookups (null = behave normally).
let userRolesReadError: { message: string } | null;
let rolesReadError: { message: string } | null;
// Result of the OB・OG role lookup by name (retireMember only); undefined = use ROLES.
let alumniLookup: QueryResult | undefined;

function resolveQuery(call: QueryCall): QueryResult {
  if (call.op === "rpc" && call.table === "soft_delete_member") return { data: TARGET_ID };
  if (call.op === "rpc" && call.table === "update_member") {
    return { data: updateRpcError ? null : TARGET_ID, error: updateRpcError };
  }
  if (call.op === "rpc" && call.table === "retire_member") {
    return { data: retireRpcError ? null : TARGET_ID, error: retireRpcError };
  }
  if (call.table === "user_roles" && call.op === "select") {
    if (userRolesReadError) return { data: null, error: userRolesReadError };
    const userId = eqValue(call, "user_id") as string;
    return { data: roleRowsFor(assignments[userId] ?? []) };
  }
  if (call.table === "roles" && call.op === "select") {
    if (rolesReadError) return { data: null, error: rolesReadError };
    const name = eqValue(call, "name");
    if (typeof name === "string") {
      if (alumniLookup !== undefined) return alumniLookup;
      return { data: ROLES.find((r) => r.name === name) ?? null };
    }
    return { data: ROLES };
  }
  if (call.table === "profiles" && call.op === "update") {
    return { data: profileUpdateRows };
  }
  if (call.table === "profiles" && call.op === "select") {
    if (profileSelectError) return { data: null, error: profileSelectError };
    if (eqValue(call, "student_number") !== undefined) {
      if (holderLookupError) return { data: null, error: holderLookupError };
      // Model the DB: the target itself always holds the number it is saved with,
      // so the lookup is only correct when it excludes the target via neq("id").
      const holders = [{ id: TARGET_ID }, ...(takenBy ? [{ id: OTHER_ID }] : [])];
      const excluded = call.filters.find(
        (f) => f.method === "neq" && f.args[0] === "id",
      )?.args[1];
      return { data: holders.filter((row) => row.id !== excluded) };
    }
    return { data: targetProfile };
  }
  return { error: null };
}

let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

// ---------------------------------------------------------------------------
// Module mocks
// ---------------------------------------------------------------------------

vi.mock("server-only", () => ({}));
vi.mock("@sentry/nextjs", () => ({ captureException: vi.fn() }));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("next/headers", () => ({ headers: vi.fn(async () => new Headers()) }));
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
    resolveAuthWithRoles: vi.fn(async () => ({
      ok: true,
      context: context(),
      access: accessFor(actor),
    })),
  };
});

const { captureException } = await import("@sentry/nextjs");
const { updateMember, deleteMember, retireMember } = await import(
  "@/app/(authenticated)/members/manage/actions"
);

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const BASE_DATA = { name: "Target", student_number: "4623045", grade: 2 };

beforeEach(() => {
  vi.mocked(captureException).mockClear();
  vi.spyOn(console, "error").mockImplementation(() => {});
  actor = "manager";
  assignments = {
    [ACTOR_ID]: [...ACTOR_ROLE_IDS.manager],
    [TARGET_ID]: [PROVISIONAL_ROLE_ID],
  };
  profileUpdateRows = [{ id: TARGET_ID }];
  updateRpcError = null;
  retireRpcError = null;
  authEmail = `${BASE_DATA.student_number}@ed.tus.ac.jp`;
  targetProfile = { id: TARGET_ID, deleted_at: null };
  takenBy = false;
  profileSelectError = null;
  holderLookupError = null;
  userRolesReadError = null;
  rolesReadError = null;
  alumniLookup = undefined;
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);
  getUserById = vi.fn(async () => ({
    data: { user: { id: TARGET_ID, email: authEmail } },
    error: null,
  }));
  Object.assign(adminDb.authAdmin, { getUserById });
});

// ---------------------------------------------------------------------------
// updateMember
// ---------------------------------------------------------------------------

describe("updateMember role assignment", () => {
  it("rejects a non-admin manager granting the admin role to themselves", async () => {
    const result = await updateMember(ACTOR_ID, {
      ...BASE_DATA,
      role_ids: [VICE_CHAIR_ROLE_ID, ADMIN_ROLE_ID],
    });

    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("rejects a non-admin manager granting the admin role to another member", async () => {
    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID, ADMIN_ROLE_ID],
    });

    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("rejects a non-admin manager removing the admin role from an admin", async () => {
    assignments[TARGET_ID] = [ADMIN_ROLE_ID, PROVISIONAL_ROLE_ID];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("lets a non-admin manager edit an admin's other roles without touching the admin role", async () => {
    assignments[TARGET_ID] = [ADMIN_ROLE_ID, PROVISIONAL_ROLE_ID];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [ADMIN_ROLE_ID, ALUMNI_ROLE_ID],
    });

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.objectContaining({
      p_user_id: TARGET_ID,
      p_role_ids: [ADMIN_ROLE_ID, ALUMNI_ROLE_ID],
    }));
  });

  it("lets a non-admin manager swap non-admin roles with a diff-based sync", async () => {
    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [ALUMNI_ROLE_ID],
    });

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.objectContaining({
      p_user_id: TARGET_ID,
      p_role_ids: [ALUMNI_ROLE_ID],
    }));
  });

  it("lets a global admin grant the admin role", async () => {
    actor = "admin";
    assignments[ACTOR_ID] = [...ACTOR_ROLE_IDS.admin];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID, ADMIN_ROLE_ID],
    });

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.objectContaining({
      p_role_ids: [PROVISIONAL_ROLE_ID, ADMIN_ROLE_ID],
    }));
  });

  it("lets a global admin revoke the admin role", async () => {
    actor = "admin";
    assignments[ACTOR_ID] = [...ACTOR_ROLE_IDS.admin];
    assignments[TARGET_ID] = [ADMIN_ROLE_ID, PROVISIONAL_ROLE_ID];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.objectContaining({
      p_role_ids: [PROVISIONAL_ROLE_ID],
    }));
  });

  it.each([
    ["会計 (accounting)", ACCOUNTING_ROLE_ID],
    ["部長 (member-management name)", CHAIR_ROLE_ID],
    ["a group leader role", GROUP_LEADER_ROLE_ID],
    ["a group member role", GROUP_GENERAL_ROLE_ID],
    ["a role with an unrecognised type", FUTURE_TYPE_ROLE_ID],
  ])("rejects a non-admin manager granting themselves %s", async (_label, roleId) => {
    const result = await updateMember(ACTOR_ID, {
      ...BASE_DATA,
      role_ids: [VICE_CHAIR_ROLE_ID, roleId],
    });

    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("rejects a non-admin manager stripping 会計 from another member", async () => {
    assignments[TARGET_ID] = [ACCOUNTING_ROLE_ID, PROVISIONAL_ROLE_ID];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("lets a global admin assign 会計 and group roles", async () => {
    actor = "admin";
    assignments[ACTOR_ID] = [...ACTOR_ROLE_IDS.admin];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID, ACCOUNTING_ROLE_ID, GROUP_LEADER_ROLE_ID],
    });

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.objectContaining({
      p_role_ids: [PROVISIONAL_ROLE_ID, ACCOUNTING_ROLE_ID, GROUP_LEADER_ROLE_ID],
    }));
  });

  it("rejects unknown role ids before writing anything", async () => {
    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [UNKNOWN_ROLE_ID],
    });

    expect(result).toEqual({ error: "入力データが不正です" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
  });

  it("rejects callers without member-management permission", async () => {
    actor = "member";
    assignments[ACTOR_ID] = [...ACTOR_ROLE_IDS.member];

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(result).toEqual({ error: "権限がありません" });
    expect(adminDb.calls).toHaveLength(0);
  });
});

// ---------------------------------------------------------------------------
// deleteMember / retireMember
// ---------------------------------------------------------------------------

describe("deleteMember / retireMember on admin targets", () => {
  it("blocks a non-admin manager from deleting an admin's account", async () => {
    assignments[TARGET_ID] = [ADMIN_ROLE_ID];

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ error: PROTECTED_TARGET_ERROR });
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("blocks a non-admin manager from retiring an admin", async () => {
    assignments[TARGET_ID] = [ADMIN_ROLE_ID];

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: PROTECTED_TARGET_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("blocks a non-admin manager from deleting the 会計 holder", async () => {
    assignments[TARGET_ID] = [ACCOUNTING_ROLE_ID];

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ error: PROTECTED_TARGET_ERROR });
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });

  it("still lets a non-admin manager delete a regular member", async () => {
    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledWith(TARGET_ID, { ban_duration: "876000h" });
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });

  it("lets a global admin delete another admin", async () => {
    actor = "admin";
    assignments[ACTOR_ID] = [...ACTOR_ROLE_IDS.admin];
    assignments[TARGET_ID] = [ADMIN_ROLE_ID];

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledWith(TARGET_ID, { ban_duration: "876000h" });
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });
});

// ---------------------------------------------------------------------------
// Profile / role writes by non-admin managers (step 13)
// ---------------------------------------------------------------------------

describe("member writes by a non-admin manager", () => {
  // Bug (item 6): profiles RLS only allows own row or admin, so the profile
  // update by 部長/副部長/会計 touched 0 rows while Auth and roles changed.
  it("updateMember writes profile and role changes through the operator JWT RPC", async () => {
    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.objectContaining({
      p_user_id: TARGET_ID,
      p_name: BASE_DATA.name,
      p_student_number: BASE_DATA.student_number,
      p_grade: BASE_DATA.grade,
    }));
    expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
  });

  it("keeps committed database changes and asks to save again when Auth metadata sync fails", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValueOnce({
      data: {},
      error: { message: "Auth unavailable" },
    } as never);

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(result).toEqual({
      error: "部員情報は保存されましたが、Auth のユーザー情報同期に失敗しました。もう一度同じ内容を保存して同期してください",
    });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_member", expect.any(Object));
    expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);

    const retry = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [PROVISIONAL_ROLE_ID],
    });

    expect(retry).toEqual({ success: true });
    expect(userDb.client.rpc.mock.calls.filter(([name]) => name === "update_member")).toHaveLength(2);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(2);
    expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
  });

  it("updateMember stops before Auth when the RPC finds no live profile", async () => {
    updateRpcError = { code: "P0002", message: "Member not found" };

    const result = await updateMember(TARGET_ID, {
      ...BASE_DATA,
      role_ids: [ALUMNI_ROLE_ID],
    });

    expect(result).toHaveProperty("error");
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
  });

  it("retireMember changes profile and roles through the operator JWT RPC", async () => {
    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("retire_member", { p_user_id: TARGET_ID });
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
  });

  it("retries committed retirement by calling the RPC and Auth sync again", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValueOnce({
      data: {},
      error: { message: "Auth unavailable" },
    } as never);

    const first = await retireMember(TARGET_ID);
    expect(first).toEqual({ error: "ユーザー情報の更新に失敗しました" });

    const retry = await retireMember(TARGET_ID);
    expect(retry).toEqual({ success: true });
    expect(userDb.client.rpc.mock.calls.filter(([name]) => name === "retire_member")).toHaveLength(2);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(2);
    expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
  });

  it("retireMember does not re-grant OB・OG and removes only the other roles", async () => {
    assignments[TARGET_ID] = [PROVISIONAL_ROLE_ID, ALUMNI_ROLE_ID];

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("retire_member", { p_user_id: TARGET_ID });
  });

  it("retireMember relies on the RPC locked permission check after a concurrent role change", async () => {
    retireRpcError = { code: "42501", message: "Protected member requires admin" };
    const result = await retireMember(TARGET_ID);
    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(userDb.client.rpc).toHaveBeenCalledWith("retire_member", { p_user_id: TARGET_ID });
  });

  it.each([
    ["P0002", "Member not found"],
    ["42501", "Protected member requires admin"],
  ])("retireMember does not report the expected RPC code %s to Sentry", async (code, message) => {
    retireRpcError = { code, message };

    await retireMember(TARGET_ID);

    expect(captureException).not.toHaveBeenCalled();
  });

  it("retireMember reports an unexpected RPC failure to Sentry", async () => {
    retireRpcError = { code: "XX000", message: "internal error" };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: "プロフィール更新に失敗しました" });
    expect(captureException).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({ message: "retireMember RPC error: XX000 internal error" }),
      { tags: { error_context: "retireMember RPC error" } },
    );
  });

  it("retireMember stops before Auth when the RPC finds no live profile", async () => {
    retireRpcError = { code: "P0002", message: "Member not found" };

    const result = await retireMember(TARGET_ID);

    expect(result).toHaveProperty("error");
    expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });
});


describe("deleteMember atomic soft delete and Auth ban", () => {
  it("bans only after a successful RPC", async () => {
    const events: string[] = [];
    userDb.client.rpc.mockImplementation(async () => {
      events.push("rpc");
      return { data: TARGET_ID, error: null };
    });
    adminDb.authAdmin.updateUserById.mockImplementation(async () => {
      events.push("ban");
      return { data: {}, error: null };
    });
    expect(await deleteMember(TARGET_ID)).toEqual({ success: true });
    expect(events).toEqual(["rpc", "ban"]);
    expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });

  it("does not ban when the RPC fails or reports no row", async () => {
    userDb.client.rpc.mockResolvedValueOnce({ data: null, error: { message: "forbidden" } });
    expect(await deleteMember(TARGET_ID)).toHaveProperty("error");
    userDb.client.rpc.mockResolvedValueOnce({ data: null, error: null });
    expect(await deleteMember(TARGET_ID)).toHaveProperty("error");
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });

  it("rejects self-delete before RPC or Auth calls", async () => {
    actor = "admin";
    expect(await deleteMember(ACTOR_ID)).toEqual({ error: "自分自身は削除できません" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("rejects callers without member management permission", async () => {
    actor = "member";
    expect(await deleteMember(TARGET_ID)).toEqual({ error: "権限がありません" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("reports a ban failure and permits retry of the already-deleted member", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValueOnce({ data: {}, error: { message: "Auth unavailable" } } as never);
    expect(await deleteMember(TARGET_ID)).toMatchObject({ error: expect.stringContaining("論理削除済み") });
    expect(console.error).toHaveBeenCalled();
    assignments[TARGET_ID] = [];
    expect(await deleteMember(TARGET_ID)).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledTimes(2);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(2);
    expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  });
});


it("reports unexpected Auth ban exceptions after the RPC succeeds", async () => {
  adminDb.authAdmin.updateUserById.mockRejectedValueOnce(new Error("connection lost"));
  expect(await deleteMember(TARGET_ID)).toMatchObject({ error: expect.stringContaining("論理削除済み") });
  expect(userDb.client.rpc).toHaveBeenCalledWith("soft_delete_member", { p_user_id: TARGET_ID });
  expect(console.error).toHaveBeenCalled();
  expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
});

// ---------------------------------------------------------------------------
// updateMember login email sync (Issue #68)
// ---------------------------------------------------------------------------

const STUDENT_NUMBER_TAKEN_ERROR = "この学籍番号はすでに登録されています";
const LOGIN_EMAIL_UPDATE_ERROR =
  "ログイン情報の更新に失敗したため、部員情報は変更していません。学籍番号が他のアカウントで使われていないか確認し、時間をおいて再試行してください";
const LOGIN_EMAIL_REVERT_ERROR =
  "部員情報は変更されていませんが、ログイン情報を元に戻せませんでした。編集画面を開き直し、そのまま保存して同期してください";
const MEMBER_NOT_FOUND_ERROR = "対象の部員が見つからないか、更新できませんでした";
const ROLE_LOOKUP_ERROR = "操作に失敗しました。しばらくしてから再試行してください。";
const METADATA_SYNC_ERROR =
  "部員情報は保存されましたが、Auth のユーザー情報同期に失敗しました。もう一度同じ内容を保存して同期してください";

const OLD_NUMBER = "4623045";
const NEW_NUMBER = "4623046";
const OLD_EMAIL = `${OLD_NUMBER}@ed.tus.ac.jp`;
const NEW_EMAIL = `${NEW_NUMBER}@ed.tus.ac.jp`;
const EMAIL_UPDATE_FAILURE = { data: {}, error: { message: "Auth unavailable" } };

function renumber(studentNumber = NEW_NUMBER) {
  return updateMember(TARGET_ID, {
    ...BASE_DATA,
    student_number: studentNumber,
    role_ids: [PROVISIONAL_ROLE_ID],
  });
}

function rpcCalls() {
  return userDb.client.rpc.mock.calls.filter(([name]) => name === "update_member");
}

// Attributes passed to the nth admin.updateUserById call (the mock is untyped).
function updatePayload(index: number): unknown {
  const call = adminDb.authAdmin.updateUserById.mock.calls[index] as unknown[] | undefined;
  return call?.[1];
}

function loggedText(): string {
  return JSON.stringify(vi.mocked(console.error).mock.calls, (_key, value) =>
    value instanceof Error ? value.message : value,
  );
}

describe("updateMember login email sync (Issue #68)", () => {
  beforeEach(() => {
    authEmail = OLD_EMAIL;
  });

  it("rewrites the Auth email before the RPC and metadata when the number changes", async () => {
    const events: string[] = [];
    adminDb.authAdmin.updateUserById.mockImplementation(async (...args: unknown[]) => {
      const attrs = args[1] as Record<string, unknown>;
      events.push("email" in attrs ? "email" : "metadata");
      return { data: {}, error: null };
    });
    userDb.client.rpc.mockImplementation(async () => {
      events.push("rpc");
      return { data: TARGET_ID, error: null };
    });

    const result = await renumber();

    expect(result).toEqual({ success: true });
    expect(events).toEqual(["email", "rpc", "metadata"]);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenNthCalledWith(1, TARGET_ID, {
      email: NEW_EMAIL,
      email_confirm: true,
    });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenNthCalledWith(
      2,
      TARGET_ID,
      expect.objectContaining({
        user_metadata: expect.objectContaining({ student_number: NEW_NUMBER }),
      }),
    );
  });

  it("does not touch the Auth email when the number is unchanged", async () => {
    authEmail = NEW_EMAIL;

    const result = await renumber();

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(1);
    expect(updatePayload(0)).not.toHaveProperty("email");
  });

  it("heals a drifted account when saved unchanged (profile new, Auth email old)", async () => {
    const result = await renumber(NEW_NUMBER);

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenNthCalledWith(1, TARGET_ID, {
      email: NEW_EMAIL,
      email_confirm: true,
    });
  });

  it("rewrites a no-mail.local email to the campus email", async () => {
    authEmail = `${OLD_NUMBER}@no-mail.local`;

    const result = await renumber(OLD_NUMBER);

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenNthCalledWith(1, TARGET_ID, {
      email: OLD_EMAIL,
      email_confirm: true,
    });
  });

  it("leaves a non-student email unchanged and only syncs metadata", async () => {
    authEmail = "accounting-system@example.invalid";

    const result = await renumber();

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(1);
    expect(updatePayload(0)).not.toHaveProperty("email");
  });

  it("matches the current email case-insensitively", async () => {
    authEmail = `${NEW_NUMBER}@ED.TUS.AC.JP`;

    const result = await renumber();

    expect(result).toEqual({ success: true });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(1);
    expect(updatePayload(0)).not.toHaveProperty("email");
  });

  it("rejects a number held by another profile before any write", async () => {
    takenBy = true;

    const result = await renumber();

    expect(result).toEqual({ error: STUDENT_NUMBER_TAKEN_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("excludes the target itself when looking up the student number holder", async () => {
    const result = await renumber();

    expect(result).toEqual({ success: true });
    const holderLookup = adminDb.calls.find(
      (call) => call.table === "profiles" && eqValue(call, "student_number") === NEW_NUMBER,
    );
    expect(holderLookup?.filters).toContainEqual({ method: "neq", args: ["id", TARGET_ID] });
  });

  it("returns a generic error when the student number holder lookup fails", async () => {
    holderLookupError = { message: "db down" };

    const result = await renumber();

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it.each([
    ["is missing", null],
    ["is soft-deleted", { id: TARGET_ID, deleted_at: "2026-01-01T00:00:00Z" }],
  ])("rejects a target profile that %s before any write", async (_label, profile) => {
    targetProfile = profile;

    const result = await renumber();

    expect(result).toEqual({ error: MEMBER_NOT_FOUND_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("returns a generic error when the profile pre-check query fails", async () => {
    profileSelectError = { message: "db down" };

    const result = await renumber();

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it.each([
    ["returns an error", () => getUserById.mockResolvedValueOnce({ data: { user: null }, error: { message: "boom" } })],
    ["returns no user", () => getUserById.mockResolvedValueOnce({ data: { user: null }, error: null })],
    ["throws", () => getUserById.mockRejectedValueOnce(new Error("connection lost"))],
  ])("returns a generic error when the Auth user lookup %s", async (_label, arrange) => {
    arrange();

    const result = await renumber();

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("maps an email_exists error from Auth to the duplicate-number message without writing the DB", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValueOnce({
      data: {},
      error: { code: "email_exists", status: 422, message: "Email address already registered" },
    } as never);

    const result = await renumber();

    expect(result).toEqual({ error: STUDENT_NUMBER_TAKEN_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(1);
  });

  it("reports an opaque 500 from Auth (real duplicate-email shape) as a login info failure", async () => {
    adminDb.authAdmin.updateUserById.mockResolvedValueOnce({
      data: {},
      error: { status: 500, code: undefined, message: "Error updating user" },
    } as never);

    const result = await renumber();

    expect(result).toEqual({ error: LOGIN_EMAIL_UPDATE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
    expect(loggedText()).not.toContain("@ed.tus.ac.jp");
  });

  it("reports a rejected Auth email update as a login info failure", async () => {
    adminDb.authAdmin.updateUserById.mockRejectedValueOnce(new Error("connection lost"));

    const result = await renumber();

    expect(result).toEqual({ error: LOGIN_EMAIL_UPDATE_ERROR });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it.each([
    ["P0002", MEMBER_NOT_FOUND_ERROR],
    ["42501", PROTECTED_ROLE_ERROR],
    ["23505", STUDENT_NUMBER_TAKEN_ERROR],
    ["XX000", "ロールの更新に失敗しました"],
  ])("restores the old email when the RPC fails with %s", async (code, expected) => {
    updateRpcError = { code, message: "rpc failed" };

    const result = await renumber();

    expect(result).toEqual({ error: expected });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(2);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenNthCalledWith(2, TARGET_ID, {
      email: OLD_EMAIL,
      email_confirm: true,
    });
  });

  it("restores the old email when the RPC reports no row", async () => {
    userDb.client.rpc.mockResolvedValueOnce({ data: null, error: null });

    const result = await renumber();

    expect(result).toEqual({ error: "ロールの更新に失敗しました" });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenNthCalledWith(2, TARGET_ID, {
      email: OLD_EMAIL,
      email_confirm: true,
    });
  });

  it("reports a revert failure and logs it without email addresses", async () => {
    updateRpcError = { code: "XX000", message: "rpc failed" };
    adminDb.authAdmin.updateUserById
      .mockResolvedValueOnce({ data: {}, error: null })
      .mockResolvedValueOnce(EMAIL_UPDATE_FAILURE as never);

    const result = await renumber();

    expect(result).toEqual({ error: LOGIN_EMAIL_REVERT_ERROR });
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(2);
    expect(console.error).toHaveBeenCalledWith(
      "[updateMember] Auth email revert failed",
      expect.objectContaining({ userId: TARGET_ID }),
    );
    expect(loggedText()).not.toContain("@ed.tus.ac.jp");
  });

  it("does not log the student number carried by a 23505 error's details", async () => {
    updateRpcError = {
      code: "23505",
      message: 'duplicate key value violates unique constraint "profiles_student_number_key"',
      details: `Key (student_number)=(${NEW_NUMBER}) already exists.`,
    };

    const result = await renumber();

    expect(result).toEqual({ error: STUDENT_NUMBER_TAKEN_ERROR });
    expect(console.error).toHaveBeenCalledWith("[updateMember] RPC error:", {
      userId: TARGET_ID,
      code: "23505",
      message: updateRpcError.message,
    });
    expect(loggedText()).not.toContain(NEW_NUMBER);
  });

  it("maps RPC 23505 to the duplicate-number message without a revert when no email changed", async () => {
    authEmail = `${NEW_NUMBER}@ed.tus.ac.jp`;
    updateRpcError = { code: "23505", message: "duplicate key" };

    const result = await renumber();

    expect(result).toEqual({ error: STUDENT_NUMBER_TAKEN_ERROR });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("keeps the new email when only the metadata sync fails", async () => {
    adminDb.authAdmin.updateUserById
      .mockResolvedValueOnce({ data: {}, error: null })
      .mockResolvedValueOnce(EMAIL_UPDATE_FAILURE as never);

    const result = await renumber();

    expect(result).toEqual({ error: METADATA_SYNC_ERROR });
    expect(rpcCalls()).toHaveLength(1);
    expect(adminDb.authAdmin.updateUserById).toHaveBeenCalledTimes(2);
    expect(updatePayload(1)).not.toHaveProperty("email");
  });
});

// ---------------------------------------------------------------------------
// Fail-closed lookups and RPC error mapping (Issue #74)
// ---------------------------------------------------------------------------

const ROLE_UPDATE_ERROR = "ロールの更新に失敗しました";
const PROFILE_UPDATE_ERROR = "プロフィール更新に失敗しました";
const SOFT_DELETE_ERROR = "部員の論理削除に失敗しました。再読み込みして確認してください";

function expectNothingWritten(): void {
  expect(userDb.client.rpc).not.toHaveBeenCalled();
  expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  expect(adminDb.authAdmin.deleteUser).not.toHaveBeenCalled();
  expect(writesTo(adminDb.calls, "user_roles")).toHaveLength(0);
  expect(writesTo(adminDb.calls, "profiles")).toHaveLength(0);
}

describe("updateMember fails closed when roles cannot be read", () => {
  const request = { ...BASE_DATA, role_ids: [PROVISIONAL_ROLE_ID] };

  it("stops before any write when the current role assignments cannot be read", async () => {
    userRolesReadError = { message: "user_roles unavailable" };

    const result = await updateMember(TARGET_ID, request);

    expect(result).toEqual({ error: ROLE_UPDATE_ERROR });
    expectNothingWritten();
  });

  it("stops before any write when the role definitions cannot be read", async () => {
    rolesReadError = { message: "roles unavailable" };

    const result = await updateMember(TARGET_ID, request);

    expect(result).toEqual({ error: ROLE_UPDATE_ERROR });
    expectNothingWritten();
  });
});

describe("retireMember fails closed and maps RPC errors", () => {
  it("stops with the lookup error when the target's role assignments cannot be read", async () => {
    userRolesReadError = { message: "user_roles unavailable" };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNothingWritten();
  });

  it("stops with the lookup error when the target's role definitions cannot be read", async () => {
    rolesReadError = { message: "roles unavailable" };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNothingWritten();
  });

  it("stops with the lookup error when the OB・OG role cannot be read", async () => {
    alumniLookup = { data: null, error: { message: "roles unavailable" } };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNothingWritten();
  });

  it("stops with the lookup error when the OB・OG role does not exist", async () => {
    alumniLookup = { data: null };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNothingWritten();
  });

  it("refuses a non-admin manager when the OB・OG role is no longer delegable", async () => {
    alumniLookup = {
      data: { ...roleById(ALUMNI_ROLE_ID)!, accounting_group_id: GROUP_ID },
    };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: PROTECTED_ROLE_ERROR });
    expectNothingWritten();
  });

  it("lets a global admin retire even when the OB・OG role is not delegable", async () => {
    actor = "admin";
    alumniLookup = {
      data: { ...roleById(ALUMNI_ROLE_ID)!, accounting_group_id: GROUP_ID },
    };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("retire_member", { p_user_id: TARGET_ID });
  });

  it("maps an unknown RPC error to the generic profile error without touching Auth", async () => {
    retireRpcError = { code: "XX000", message: "unexpected" };

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: PROFILE_UPDATE_ERROR });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });

  it("maps an RPC that returns a different user id to the generic profile error", async () => {
    userDb.client.rpc.mockResolvedValueOnce({ data: OTHER_ID, error: null });

    const result = await retireMember(TARGET_ID);

    expect(result).toEqual({ error: PROFILE_UPDATE_ERROR });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });
});

describe("deleteMember fails closed when the target's roles cannot be read", () => {
  it("stops with the lookup error for a non-admin manager", async () => {
    userRolesReadError = { message: "user_roles unavailable" };

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNothingWritten();
  });

  it("stops with the lookup error when the role definitions cannot be read", async () => {
    rolesReadError = { message: "roles unavailable" };

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ error: ROLE_LOOKUP_ERROR });
    expectNothingWritten();
  });

  it("does not need the role lookup for a global admin", async () => {
    actor = "admin";
    userRolesReadError = { message: "user_roles unavailable" };

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("soft_delete_member", { p_user_id: TARGET_ID });
  });

  it("reports a failed soft delete without banning when the RPC returns a different id", async () => {
    userDb.client.rpc.mockResolvedValueOnce({ data: OTHER_ID, error: null });

    const result = await deleteMember(TARGET_ID);

    expect(result).toEqual({ error: SOFT_DELETE_ERROR });
    expect(adminDb.authAdmin.updateUserById).not.toHaveBeenCalled();
  });
});
