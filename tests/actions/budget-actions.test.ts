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
const GROUP_ID = "a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1";
const BUDGET_ID = "b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2";

const CURRENT_FY = 2026;
const PAST_FY = 2025;
const KNOWN_YEARS = [PAST_FY, CURRENT_FY];

type Actor = "admin" | "accounting" | "leader";

const ACTOR_ROLES: Record<
  Actor,
  Array<{ name: string; type: string; accountingGroupId: string | null }>
> = {
  admin: [{ name: "Local Admin", type: "admin", accountingGroupId: null }],
  accounting: [{ name: "会計", type: "accounting", accountingGroupId: null }],
  leader: [{ name: "leader", type: "leader", accountingGroupId: GROUP_ID }],
};

function accessFor(actor: Actor) {
  const roles = ACTOR_ROLES[actor];
  const groupRoleTypes: Record<string, string[]> = {};
  for (const r of roles) {
    if (r.accountingGroupId) groupRoleTypes[r.accountingGroupId] = [r.type];
  }
  const isAdmin = roles.some((r) => r.type === "admin");
  const hasAccountingRole = roles.some((r) => r.name === "会計");
  return {
    roles,
    isTier7: false,
    isAdmin,
    hasAccountingRole,
    canManageMembers: isAdmin || hasAccountingRole,
    groupRoleTypes,
  };
}

let actor: Actor;
// Error returned by resolveAuthWithRoles (null = signed in with `actor`'s roles).
let authFailure: string | null;
let existingBudget: { id: string } | null;
let budgetWriteRows: Array<{ id: string }>;
let groupWriteRows: Array<{ id: string }>;
let upsertBudgetError: { code: string; message: string } | null;
let deleteGroupYearError: { code: string; message: string } | null;
let fiscalYearReadError: { message: string } | null;
let createFiscalYearError: { code: string; message: string } | null;
let createGroupError: { code: string; message: string } | null;
let toggleGroupError: { code: string; message: string } | null;

function resolveQuery(call: QueryCall): QueryResult {
  if (call.op === "rpc") {
    if (call.table === "upsert_budget") {
      return upsertBudgetError
        ? { data: null, error: upsertBudgetError }
        : { data: BUDGET_ID };
    }
    if (call.table === "create_fiscal_year_budgets") {
      if (createFiscalYearError) return { data: null, error: createFiscalYearError };
      return { data: (call.payload as { p_year: number }).p_year };
    }
    if (call.table === "toggle_accounting_group_active") {
      if (toggleGroupError) return { data: null, error: toggleGroupError };
      return groupWriteRows.length === 0
        ? { data: null, error: { code: "P0002", message: "group missing" } }
        : { data: GROUP_ID };
    }
    if (call.table === "delete_group_year_data") {
      return { data: null, error: deleteGroupYearError };
    }
    if (call.table === "create_accounting_group") {
      return createGroupError
        ? { data: null, error: createGroupError }
        : { data: GROUP_ID };
    }
  }
  if (call.table === "fiscal_years" && call.op === "select") {
    if (fiscalYearReadError) return { data: null, error: fiscalYearReadError };
    const year = eqValue(call, "year");
    if (typeof year === "number") {
      return KNOWN_YEARS.includes(year)
        ? { data: { year, is_current: year === CURRENT_FY } }
        : { data: null };
    }
    return { data: { year: CURRENT_FY, is_current: true } };
  }
  if (call.table === "budgets" && call.op === "select") {
    return { data: existingBudget };
  }
  if (call.table === "budgets") {
    return { data: budgetWriteRows };
  }
  if (call.table === "accounting_groups") {
    return { data: call.op === "insert" ? groupWriteRows[0] : groupWriteRows };
  }
  return { error: null };
}

let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

// ---------------------------------------------------------------------------
// Module mocks
// ---------------------------------------------------------------------------

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn(), updateTag: vi.fn() }));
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
    resolveAuthWithRoles: vi.fn(async () => {
      if (authFailure !== null) return { ok: false, error: authFailure };
      return { ok: true, context: context(), access: accessFor(actor) };
    }),
  };
});

const { upsertBudget, toggleAccountingGroupActive, createAccountingGroup,
  deleteGroupYearData, createFiscalYearBudgets } = await import(
  "@/app/(authenticated)/budget/actions"
);

function budgetRpcCalls() {
  return userDb.calls.filter((call) => call.table === "upsert_budget");
}

beforeEach(() => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  actor = "admin";
  authFailure = null;
  fiscalYearReadError = null;
  createFiscalYearError = null;
  createGroupError = null;
  toggleGroupError = null;
  existingBudget = null;
  budgetWriteRows = [{ id: BUDGET_ID }];
  groupWriteRows = [{ id: GROUP_ID }];
  upsertBudgetError = null;
  deleteGroupYearError = null;
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);
});

// ---------------------------------------------------------------------------
// upsertBudget (R5)
// ---------------------------------------------------------------------------

describe("upsertBudget", () => {
  // Bug (R5): the page shows the edit dialog to 会計, the server rejected it.
  it("lets 会計 set the current fiscal year's budget", async () => {
    actor = "accounting";

    const result = await upsertBudget(GROUP_ID, 5000, CURRENT_FY);

    expect(result).toEqual({ success: true });
    expect(budgetRpcCalls()).toHaveLength(1);
    expect(budgetRpcCalls()[0].payload).toEqual({
      p_group_id: GROUP_ID,
      p_amount: 5000,
      p_fiscal_year: CURRENT_FY,
      p_carryover_amount: 0,
    });
    expect(writesTo(adminDb.calls, "budgets")).toHaveLength(0);
  });

  // Bug (R5, D4): the server let group leaders edit their group's budget.
  it("rejects a group leader", async () => {
    actor = "leader";

    const result = await upsertBudget(GROUP_ID, 5000, CURRENT_FY);

    expect(result).toHaveProperty("error");
    expect(budgetRpcCalls()).toHaveLength(0);
  });

  it("lets admins edit a past fiscal year", async () => {
    const result = await upsertBudget(GROUP_ID, 5000, PAST_FY);

    expect(result).toEqual({ success: true });
    expect(budgetRpcCalls()[0].payload).toMatchObject({ p_fiscal_year: PAST_FY });
  });

  it("rejects 会計 editing a past fiscal year", async () => {
    actor = "accounting";

    const result = await upsertBudget(GROUP_ID, 5000, PAST_FY);

    expect(result).toEqual({ error: "予算の編集権限がありません" });
    expect(budgetRpcCalls()).toHaveLength(0);
  });

  it("rejects an unknown fiscal year", async () => {
    const result = await upsertBudget(GROUP_ID, 5000, 2030);

    expect(result).toEqual({ error: "会計年度が未設定です" });
    expect(budgetRpcCalls()).toHaveLength(0);
  });

  it("uses the current fiscal year resolved on the server when none is given", async () => {
    actor = "accounting";

    const result = await upsertBudget(GROUP_ID, 5000);

    expect(result).toEqual({ success: true });
    expect(budgetRpcCalls()[0].payload).toMatchObject({ p_fiscal_year: CURRENT_FY });
  });

  it("reports an error when the update of an existing budget touched no row", async () => {
    upsertBudgetError = { code: "23503", message: "foreign key" };

    const result = await upsertBudget(GROUP_ID, 5000, CURRENT_FY);

    expect(result).toEqual({ error: "予算の保存に失敗しました" });
    expect(budgetRpcCalls()).toHaveLength(1);
    expect(writesTo(adminDb.calls, "budgets")).toHaveLength(0);
  });
});

describe("toggleAccountingGroupActive", () => {
  it("toggles a group for an admin", async () => {
    const result = await toggleAccountingGroupActive(GROUP_ID, false);

    expect(result).toEqual({ success: true });
  });

  // Review finding: a missing group (0 rows) was reported as success.
  it("reports an error when no group was updated", async () => {
    groupWriteRows = [];

    const result = await toggleAccountingGroupActive(GROUP_ID, false);

    expect(result).toEqual({ error: "対象の会計グループが見つかりません" });
  });

  it("lets non-admin 会計 toggle a group", async () => {
    actor = "accounting";

    const result = await toggleAccountingGroupActive(GROUP_ID, false);

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("toggle_accounting_group_active", {
      p_group_id: GROUP_ID,
      p_is_active: false,
    });
    expect(writesTo(adminDb.calls, "accounting_groups")).toHaveLength(0);
  });
});

describe("accounting group management preserves D4", () => {
  beforeEach(() => { actor = "accounting"; });

  it("creates a group with a current-year budget", async () => {
    expect(await createAccountingGroup("New group", "general", CURRENT_FY, 1000))
      .toEqual({ success: true, groupId: GROUP_ID });
    expect(userDb.client.rpc).toHaveBeenCalledWith("create_accounting_group", expect.objectContaining({
      p_name: "New group",
      p_type: "general",
      p_fiscal_year: CURRENT_FY,
      p_amount: 1000,
      p_carryover_amount: 0,
    }));
  });

  it("creates a group without a budget", async () => {
    expect(await createAccountingGroup("New group", "general"))
      .toEqual({ success: true, groupId: GROUP_ID });
    const groupCall = userDb.calls.find((call) => call.table === "create_accounting_group");
    expect(groupCall?.payload).toEqual({
      p_name: "New group",
      p_type: "general",
      p_amount: 0,
      p_carryover_amount: 0,
    });
  });

  it("accepts the team type", async () => {
    expect(await createAccountingGroup("Team group", "team"))
      .toEqual({ success: true, groupId: GROUP_ID });
    expect(userDb.client.rpc).toHaveBeenCalledWith("create_accounting_group", expect.objectContaining({
      p_type: "team",
    }));
  });

  it.each(["club", "部門", ""])("rejects type %j before calling the RPC", async (type) => {
    expect(await createAccountingGroup("New group", type))
      .toEqual({ error: "入力データが不正です" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("returns an error without partial success when group and budget RPC fails", async () => {
    userDb.client.rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "23503", message: "budget foreign key failure" },
    });

    const result = await createAccountingGroup("Atomic group", "general", CURRENT_FY, 1000);

    expect(result).toEqual({ error: "会計グループの作成に失敗しました" });
    expect(result).not.toHaveProperty("success");
    expect(writesTo(adminDb.calls, "accounting_groups")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "budgets")).toHaveLength(0);
  });

  it("explains that subsidy-linked transactions block group/year deletion", async () => {
    deleteGroupYearError = { code: "23503", message: "Group year has subsidy-linked transactions" };

    const result = await deleteGroupYearData(GROUP_ID, CURRENT_FY);

    expect(result).toEqual({ error: "支援金と結びついた取引があるため削除できません" });
  });

  it.each([
    ["P0002", "会計年度が未設定です"],
    ["42501", "データを削除する権限がありません"],
    ["XX000", "予算データの削除に失敗しました"],
  ])("keeps the existing message for RPC error %s", async (code, message) => {
    deleteGroupYearError = { code, message: "rpc failed" };

    expect(await deleteGroupYearData(GROUP_ID, CURRENT_FY)).toEqual({ error: message });
  });

  it("deletes current group/year transactions and budget", async () => {
    expect(await deleteGroupYearData(GROUP_ID, CURRENT_FY)).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("delete_group_year_data", {
      p_group_id: GROUP_ID,
      p_fiscal_year: CURRENT_FY,
    });
    expect(writesTo(adminDb.calls, "transactions")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "budgets")).toHaveLength(0);
  });

  it.each(["create", "delete"] as const)("rejects past-year budget %s before any service write", async (operation) => {
    const result = operation === "create"
      ? await createAccountingGroup("Past group", "general", PAST_FY, 1000)
      : await deleteGroupYearData(GROUP_ID, PAST_FY);
    expect(result).toEqual({ error: "予算の編集権限がありません" });
    expect(adminDb.calls).toHaveLength(0);
    expect(userDb.calls.filter((call) => call.op === "rpc")).toHaveLength(0);
  });

  it.each([null, { message: "db down" }])("fails closed for an unknown or unreadable fiscal year (%s)", async (error) => {
    userDb = createSupabaseMock(() => ({ data: null, error }));
    expect(await deleteGroupYearData(GROUP_ID, CURRENT_FY)).toHaveProperty("error");
    expect(await createAccountingGroup("New group", "general", CURRENT_FY, 1000))
      .toHaveProperty("error");
    expect(adminDb.calls).toHaveLength(0);
  });

  it("keeps admin past-year group management", async () => {
    actor = "admin";
    expect(await deleteGroupYearData(GROUP_ID, PAST_FY)).toEqual({ success: true });
  });

  it("creates a fiscal year and its initial budgets as non-admin 会計", async () => {
    expect(await createFiscalYearBudgets(2027, [{ groupId: GROUP_ID, amount: 1000 }]))
      .toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("create_fiscal_year_budgets", {
      p_year: 2027,
      p_budgets: [{ groupId: GROUP_ID, amount: 1000, carryoverAmount: 0 }],
    });
    expect(writesTo(adminDb.calls, "fiscal_years")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "budgets")).toHaveLength(0);
  });

  it("denies group management to a leader", async () => {
    actor = "leader";
    expect(await createAccountingGroup("Forbidden", "general")).toHaveProperty("error");
    expect(await deleteGroupYearData(GROUP_ID, CURRENT_FY)).toHaveProperty("error");
    expect(await toggleAccountingGroupActive(GROUP_ID, false)).toHaveProperty("error");
    expect(adminDb.calls).toHaveLength(0);
  });
});

// ---------------------------------------------------------------------------
// Guards: invalid input, unauthenticated session, denied role (Issue #74)
// ---------------------------------------------------------------------------

const INVALID_INPUT_ERROR = "入力データが不正です";
const AUTH_REQUIRED_ERROR = "認証が必要です";

type BudgetAction = {
  name: string;
  call: () => Promise<unknown>;
  callWithInvalidInput: () => Promise<unknown>;
  // Error for a signed-in user whose role does not allow the action.
  deniedError: string;
};

const BUDGET_ACTIONS: BudgetAction[] = [
  {
    name: "upsertBudget",
    call: () => upsertBudget(GROUP_ID, 5000, CURRENT_FY),
    callWithInvalidInput: () => upsertBudget("not-a-uuid", 5000, CURRENT_FY),
    deniedError: "予算の編集権限がありません",
  },
  {
    name: "createFiscalYearBudgets",
    call: () => createFiscalYearBudgets(2027, [{ groupId: GROUP_ID, amount: 1000 }]),
    callWithInvalidInput: () => createFiscalYearBudgets(1999, []),
    deniedError: "新規年度を作成する権限がありません",
  },
  {
    name: "toggleAccountingGroupActive",
    call: () => toggleAccountingGroupActive(GROUP_ID, false),
    callWithInvalidInput: () => toggleAccountingGroupActive("not-a-uuid", false),
    deniedError: "グループの有効/無効を切り替える権限がありません",
  },
  {
    name: "deleteGroupYearData",
    call: () => deleteGroupYearData(GROUP_ID, CURRENT_FY),
    callWithInvalidInput: () => deleteGroupYearData("not-a-uuid", CURRENT_FY),
    deniedError: "データを削除する権限がありません",
  },
  {
    name: "createAccountingGroup",
    call: () => createAccountingGroup("New group", "general"),
    callWithInvalidInput: () => createAccountingGroup("", "general"),
    deniedError: "会計グループを作成する権限がありません",
  },
];

function expectNoBudgetWrites(): void {
  expect(userDb.calls.filter((call) => call.op === "rpc")).toHaveLength(0);
  expect(adminDb.calls).toHaveLength(0);
}

describe.each(BUDGET_ACTIONS)("$name guards", (action) => {
  it("rejects invalid input before resolving the session", async () => {
    const { resolveAuthWithRoles } = await import("@/lib/auth/context");
    vi.mocked(resolveAuthWithRoles).mockClear();

    const result = await action.callWithInvalidInput();

    expect(result).toEqual({ error: INVALID_INPUT_ERROR });
    expect(resolveAuthWithRoles).not.toHaveBeenCalled();
    expectNoBudgetWrites();
  });

  it("rejects an unauthenticated session without reading or writing", async () => {
    authFailure = AUTH_REQUIRED_ERROR;

    const result = await action.call();

    expect(result).toEqual({ error: AUTH_REQUIRED_ERROR });
    expect(userDb.calls).toHaveLength(0);
    expect(adminDb.calls).toHaveLength(0);
  });

  it("denies a group leader with the action-specific message", async () => {
    actor = "leader";

    const result = await action.call();

    expect(result).toEqual({ error: action.deniedError });
    expectNoBudgetWrites();
  });
});

describe("budget RPC error mapping", () => {
  it.each([
    ["P0002", "会計年度が未設定です"],
    ["42501", "予算の編集権限がありません"],
    ["XX000", "予算の保存に失敗しました"],
  ])("upsertBudget maps RPC error %s", async (code, message) => {
    upsertBudgetError = { code, message: "rpc failed" };

    expect(await upsertBudget(GROUP_ID, 5000, CURRENT_FY)).toEqual({ error: message });
  });

  it("upsertBudget fails closed when the fiscal year cannot be read", async () => {
    fiscalYearReadError = { message: "db down" };

    const result = await upsertBudget(GROUP_ID, 5000, CURRENT_FY);

    expect(result).toEqual({ error: "会計年度の取得に失敗しました" });
    expectNoBudgetWrites();
  });

  it.each([
    ["23505", "2027年度は既に存在します"],
    ["42501", "新規年度を作成する権限がありません"],
    ["XX000", "年度または予算の作成に失敗しました"],
  ])("createFiscalYearBudgets maps RPC error %s", async (code, message) => {
    actor = "accounting";
    createFiscalYearError = { code, message: "rpc failed" };

    expect(await createFiscalYearBudgets(2027, [{ groupId: GROUP_ID, amount: 1000 }]))
      .toEqual({ error: message });
  });

  it("createFiscalYearBudgets rejects an RPC that returns a different year", async () => {
    userDb.client.rpc.mockResolvedValueOnce({ data: 2028, error: null });

    const result = await createFiscalYearBudgets(2027, [{ groupId: GROUP_ID, amount: 1000 }]);

    expect(result).toEqual({ error: "年度または予算の作成に失敗しました" });
  });

  it.each([
    ["P0002", "対象の会計グループが見つかりません"],
    ["XX000", "グループの状態更新に失敗しました"],
  ])("toggleAccountingGroupActive maps RPC error %s", async (code, message) => {
    toggleGroupError = { code, message: "rpc failed" };

    expect(await toggleAccountingGroupActive(GROUP_ID, false)).toEqual({ error: message });
  });

  it.each([
    ["23505", "「New group」は既に存在します"],
    ["P0002", "会計年度が未設定です"],
    ["42501", "会計グループを作成する権限がありません"],
    ["XX000", "会計グループの作成に失敗しました"],
  ])("createAccountingGroup maps RPC error %s", async (code, message) => {
    createGroupError = { code, message: "rpc failed" };

    expect(await createAccountingGroup("New group", "general")).toEqual({ error: message });
  });
});
