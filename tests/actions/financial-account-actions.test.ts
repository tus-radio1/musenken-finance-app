import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { FINANCIAL_ACCOUNT_DB_MESSAGES } from "@/lib/financial-accounts";
import {
  createSupabaseMock,
  eqValue,
  writesTo,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const WALLET_ID = "81818181-8181-4181-8181-818181818181";

type Role = "admin" | "accounting" | "chair" | "member";

const ROLE_ASSIGNMENTS: Record<Role, { name: string; type: string; accountingGroupId: string | null }> = {
  admin: { name: "Local Admin", type: "admin", accountingGroupId: null },
  accounting: { name: "会計", type: "accounting", accountingGroupId: null },
  chair: { name: "部長", type: "general", accountingGroupId: null },
  member: { name: "member", type: "general", accountingGroupId: null },
};

let role: Role;
let authFailure: string | null;
let writeResult: QueryResult;
let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn(), updateTag: vi.fn() }));
vi.mock("@/lib/report-error", () => ({ reportError: vi.fn(), captureError: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: vi.fn(async () => {
    if (authFailure !== null) return { ok: false, error: authFailure };
    return {
      ok: true,
      context: { supabase: db.client, user: { id: ACTOR_ID }, userId: ACTOR_ID, profileId: ACTOR_ID, studentNumber: null },
      access: buildRoleAccess([ROLE_ASSIGNMENTS[role]]),
    };
  }),
}));

const { createFinancialAccount, renameFinancialAccount, setFinancialAccountActive } = await import(
  "@/app/(authenticated)/admin/financial-accounts/actions"
);
const { reportError } = await import("@/lib/report-error");
const { revalidatePath } = await import("next/cache");

const FORBIDDEN = "財布を管理する権限がありません";
const walletWrites = () => writesTo(db.calls, "financial_accounts");

beforeEach(() => {
  vi.mocked(reportError).mockClear();
  vi.mocked(revalidatePath).mockClear();
  role = "admin";
  authFailure = null;
  writeResult = { data: [{ id: WALLET_ID }], error: null };
  db = createSupabaseMock((call: QueryCall) => (call.table === "financial_accounts" ? writeResult : { error: null }));
});

describe("createFinancialAccount", () => {
  it("inserts only the trimmed name and type, never order or active flag", async () => {
    const result = await createFinancialAccount({
      name: "  予備金庫 ",
      type: "cash",
      display_order: 1,
      is_active: false,
    });

    expect(result).toEqual({ success: true });
    expect(walletWrites()).toHaveLength(1);
    expect(walletWrites()[0]).toMatchObject({ op: "insert", payload: { name: "予備金庫", type: "cash" } });
    expect(Object.keys(walletWrites()[0]?.payload as object).sort()).toEqual(["name", "type"]);
  });

  it("revalidates every page that reads wallets and the audit log", async () => {
    await createFinancialAccount({ name: "口座", type: "bank" });

    const paths = vi.mocked(revalidatePath).mock.calls.map(([path]) => path);
    expect(paths).toEqual(
      expect.arrayContaining(["/admin/financial-accounts", "/ledger", "/applications", "/", "/audit-logs"]),
    );
  });

  it.each(["accounting", "chair", "member"] as const)("denies %s before touching the database", async (who) => {
    role = who;

    expect(await createFinancialAccount({ name: "口座", type: "bank" })).toEqual({ error: FORBIDDEN });
    expect(db.calls).toHaveLength(0);
  });

  it("returns the sign-in failure from the auth check", async () => {
    authFailure = "ログインが必要です";

    expect(await createFinancialAccount({ name: "口座", type: "bank" })).toEqual({ error: "ログインが必要です" });
    expect(db.calls).toHaveLength(0);
  });

  it.each([
    ["an empty name", { name: "", type: "cash" }],
    ["a blank name", { name: "   ", type: "cash" }],
    ["a 51-character name", { name: "x".repeat(51), type: "cash" }],
    ["an unknown type", { name: "口座", type: "crypto" }],
    ["a missing type", { name: "口座" }],
    ["a non-object", null],
  ])("rejects %s without writing", async (_label, input) => {
    expect(await createFinancialAccount(input)).toHaveProperty("error");
    expect(db.calls).toHaveLength(0);
  });

  it("maps a unique-name violation to the duplicate message without reporting it", async () => {
    writeResult = { data: null, error: { code: "23505", message: "duplicate key" } };

    expect(await createFinancialAccount({ name: "金庫", type: "cash" })).toEqual({
      error: "同じ名前の財布がすでにあります（停止中のものを含みます）",
    });
    expect(reportError).not.toHaveBeenCalled();
  });

  it("maps an RLS refusal to the permission message", async () => {
    writeResult = { data: null, error: { code: "42501", message: "rls" } };

    expect(await createFinancialAccount({ name: "口座", type: "bank" })).toEqual({ error: FORBIDDEN });
    expect(reportError).not.toHaveBeenCalled();
  });

  it("maps a CHECK violation to the invalid-input message", async () => {
    writeResult = { data: null, error: { code: "23514", message: "financial_accounts_name_check" } };

    expect(await createFinancialAccount({ name: "口座", type: "bank" })).toEqual({ error: "入力データが不正です" });
  });

  it("reports an unexpected database error and shows a generic message", async () => {
    writeResult = { data: null, error: { code: "XX000", message: "secret internal detail" } };

    const result = await createFinancialAccount({ name: "口座", type: "bank" });

    expect(result).toEqual({ error: "財布の追加に失敗しました" });
    expect(reportError).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(result)).not.toContain("secret internal detail");
  });
});

describe("renameFinancialAccount", () => {
  it("updates only the name of the targeted wallet", async () => {
    const result = await renameFinancialAccount(WALLET_ID, { name: " 新しい名前 ", type: "bank" });

    expect(result).toEqual({ success: true });
    const [write] = walletWrites();
    expect(write).toMatchObject({ op: "update", payload: { name: "新しい名前" } });
    expect(Object.keys(write?.payload as object)).toEqual(["name"]);
    expect(eqValue(write as QueryCall, "id")).toBe(WALLET_ID);
    expect(revalidatePath).toHaveBeenCalledWith("/admin/financial-accounts");
  });

  it.each(["accounting", "member"] as const)("denies %s before touching the database", async (who) => {
    role = who;

    expect(await renameFinancialAccount(WALLET_ID, { name: "x" })).toEqual({ error: FORBIDDEN });
    expect(db.calls).toHaveLength(0);
  });

  it("rejects a malformed id and invalid input without writing", async () => {
    expect(await renameFinancialAccount("not-a-uuid", { name: "x" })).toEqual({ error: "入力データが不正です" });
    expect(await renameFinancialAccount(WALLET_ID, { name: "" })).toHaveProperty("error");
    expect(await renameFinancialAccount(WALLET_ID, { name: "x".repeat(51) })).toHaveProperty("error");
    expect(db.calls).toHaveLength(0);
  });

  it("reports a missing wallet when nothing was updated", async () => {
    writeResult = { data: [], error: null };

    expect(await renameFinancialAccount(WALLET_ID, { name: "x" })).toEqual({ error: "対象の財布が見つかりません" });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("maps a unique-name violation to the duplicate message", async () => {
    writeResult = { data: null, error: { code: "23505", message: "duplicate key" } };

    expect(await renameFinancialAccount(WALLET_ID, { name: "金庫" })).toEqual({
      error: "同じ名前の財布がすでにあります（停止中のものを含みます）",
    });
  });

  it("reports an unexpected database error with a generic message", async () => {
    writeResult = { data: null, error: { code: "XX000", message: "boom" } };

    expect(await renameFinancialAccount(WALLET_ID, { name: "x" })).toEqual({ error: "財布の名前の変更に失敗しました" });
    expect(reportError).toHaveBeenCalledTimes(1);
  });
});

describe("setFinancialAccountActive", () => {
  it.each([false, true])("sets is_active to %s on the targeted wallet", async (isActive) => {
    const result = await setFinancialAccountActive(WALLET_ID, isActive);

    expect(result).toEqual({ success: true });
    const [write] = walletWrites();
    expect(write).toMatchObject({ op: "update", payload: { is_active: isActive } });
    expect(Object.keys(write?.payload as object)).toEqual(["is_active"]);
    expect(eqValue(write as QueryCall, "id")).toBe(WALLET_ID);
    expect(revalidatePath).toHaveBeenCalledWith("/audit-logs");
  });

  it.each(["accounting", "chair", "member"] as const)("denies %s before touching the database", async (who) => {
    role = who;

    expect(await setFinancialAccountActive(WALLET_ID, false)).toEqual({ error: FORBIDDEN });
    expect(db.calls).toHaveLength(0);
  });

  it("rejects a malformed id and a non-boolean flag without writing", async () => {
    expect(await setFinancialAccountActive("1", false)).toEqual({ error: "入力データが不正です" });
    expect(await setFinancialAccountActive(WALLET_ID, "false")).toEqual({ error: "入力データが不正です" });
    expect(await setFinancialAccountActive(WALLET_ID, undefined)).toEqual({ error: "入力データが不正です" });
    expect(db.calls).toHaveLength(0);
  });

  it("reports a missing wallet when nothing was updated", async () => {
    writeResult = { data: [], error: null };

    expect(await setFinancialAccountActive(WALLET_ID, false)).toEqual({ error: "対象の財布が見つかりません" });
  });

  it.each([
    [FINANCIAL_ACCOUNT_DB_MESSAGES.lastActiveCash, "有効な金庫が 1 つもなくなるため、停止できません。先に別の金庫を追加してください"],
    [FINANCIAL_ACCOUNT_DB_MESSAGES.nonzeroBalance, "残高が 0 円ではないため、停止できません。先に資金移動で別の財布へ移してください"],
    [FINANCIAL_ACCOUNT_DB_MESSAGES.immutableColumn, "この操作はできません"],
    [FINANCIAL_ACCOUNT_DB_MESSAGES.deleteNotAllowed, "この操作はできません"],
    ["financial_accounts_name_check", "入力データが不正です"],
  ])("maps the 23514 message %s to a Japanese refusal without reporting it", async (message, expected) => {
    writeResult = { data: null, error: { code: "23514", message } };

    expect(await setFinancialAccountActive(WALLET_ID, false)).toEqual({ error: expected });
    expect(reportError).not.toHaveBeenCalled();
  });

  it("maps an RLS refusal to the permission message", async () => {
    writeResult = { data: null, error: { code: "42501", message: "rls" } };

    expect(await setFinancialAccountActive(WALLET_ID, true)).toEqual({ error: FORBIDDEN });
  });

  it("reports an unexpected database error with the wording of the attempted change", async () => {
    writeResult = { data: null, error: { code: "XX000", message: "boom" } };

    expect(await setFinancialAccountActive(WALLET_ID, false)).toEqual({ error: "財布の停止に失敗しました" });
    expect(await setFinancialAccountActive(WALLET_ID, true)).toEqual({ error: "財布の再開に失敗しました" });
    expect(reportError).toHaveBeenCalledTimes(2);
  });
});
