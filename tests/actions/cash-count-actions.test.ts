import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { emptyYen } from "@/lib/cash-count";
import {
  createSupabaseMock,
  eqValue,
  writesTo,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const RECORD_ID = "c2c2c2c2-c2c2-4c2c-8c2c-c2c2c2c2c2c2";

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

const { createCashCount, updateCashCount, deleteCashCount } = await import(
  "@/app/(authenticated)/cash-box/actions"
);
const { reportError } = await import("@/lib/report-error");
const { revalidatePath } = await import("next/cache");

function validInput(overrides: Record<string, unknown> = {}) {
  return {
    countedOn: "2026-12-14",
    yen: { ...emptyYen(), yen_10000: 2, yen_500: 3 },
    foreignItems: [{ currency: "USD", denomination: 0.25, quantity: 4 }],
    note: "  月末  ",
    ...overrides,
  };
}

const cashCountWrites = () => writesTo(db.calls, "cash_counts");

beforeEach(() => {
  vi.mocked(reportError).mockClear();
  vi.mocked(revalidatePath).mockClear();
  role = "accounting";
  authFailure = null;
  writeResult = { data: [{ id: RECORD_ID }], error: null };
  db = createSupabaseMock((call: QueryCall) => (call.table === "cash_counts" ? writeResult : { error: null }));
});

describe("createCashCount", () => {
  it.each(["admin", "accounting"] as const)("lets %s insert a validated row", async (who) => {
    role = who;

    const result = await createCashCount(validInput());

    expect(result).toEqual({ success: true });
    expect(cashCountWrites()).toHaveLength(1);
    expect(cashCountWrites()[0]).toMatchObject({ op: "insert" });
    expect(cashCountWrites()[0]?.payload).toEqual({
      counted_on: "2026-12-14",
      yen_10000: 2,
      yen_5000: 0,
      yen_2000: 0,
      yen_1000: 0,
      yen_500: 3,
      yen_100: 0,
      yen_50: 0,
      yen_10: 0,
      yen_5: 0,
      yen_1: 0,
      foreign_items: [{ currency: "USD", denomination: 0.25, quantity: 4 }],
      note: "月末",
    });
    expect(revalidatePath).toHaveBeenCalledWith("/cash-box");
  });

  it("never sends writer columns from the caller", async () => {
    await createCashCount({ ...validInput(), created_by: "someone", createdBy: "someone" });

    const payload = cashCountWrites()[0]?.payload as Record<string, unknown>;
    expect(payload).not.toHaveProperty("created_by");
    expect(payload).not.toHaveProperty("createdBy");
    expect(payload).not.toHaveProperty("updated_by");
  });

  it.each(["chair", "member"] as const)("denies %s before touching the database", async (who) => {
    role = who;

    const result = await createCashCount(validInput());

    expect(result).toEqual({ error: "金庫の枚数を操作する権限がありません" });
    expect(db.calls).toHaveLength(0);
  });

  it("returns the sign-in failure from the auth check", async () => {
    authFailure = "ログインが必要です";

    expect(await createCashCount(validInput())).toEqual({ error: "ログインが必要です" });
    expect(db.calls).toHaveLength(0);
  });

  it.each([
    ["a negative quantity", { yen: { ...emptyYen(), yen_1: -1 } }],
    ["a bad date", { countedOn: "2026-02-30" }],
    ["an unknown currency", { foreignItems: [{ currency: "XXX", denomination: 1, quantity: 1 }] }],
    ["a 3-decimal denomination", { foreignItems: [{ currency: "USD", denomination: 0.125, quantity: 1 }] }],
    ["a 501-character note", { note: "x".repeat(501) }],
  ])("rejects %s without writing", async (_label, overrides) => {
    const result = await createCashCount(validInput(overrides));

    expect(result).toHaveProperty("error");
    expect(db.calls).toHaveLength(0);
  });

  it("rejects input that is not an object", async () => {
    expect(await createCashCount(null)).toHaveProperty("error");
    expect(db.calls).toHaveLength(0);
  });

  it("reports an unexpected database error and shows a generic message", async () => {
    writeResult = { data: null, error: { code: "XX000", message: "secret internal detail" } };

    const result = await createCashCount(validInput());

    expect(result).toEqual({ error: "金庫の枚数の登録に失敗しました" });
    expect(reportError).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(result)).not.toContain("secret internal detail");
  });

  it("maps an RLS refusal to the permission message without reporting it", async () => {
    writeResult = { data: null, error: { code: "42501", message: "rls" } };

    expect(await createCashCount(validInput())).toEqual({ error: "金庫の枚数を操作する権限がありません" });
    expect(reportError).not.toHaveBeenCalled();
  });

  it("maps a CHECK violation to the invalid-input message", async () => {
    writeResult = { data: null, error: { code: "23514", message: "check" } };

    expect(await createCashCount(validInput())).toEqual({ error: "入力データが不正です" });
  });
});

describe("updateCashCount", () => {
  it("updates the targeted row by id", async () => {
    const result = await updateCashCount(RECORD_ID, validInput());

    expect(result).toEqual({ success: true });
    const [write] = cashCountWrites();
    expect(write).toMatchObject({ op: "update" });
    expect(eqValue(write as QueryCall, "id")).toBe(RECORD_ID);
    expect(revalidatePath).toHaveBeenCalledWith("/cash-box");
  });

  it("denies a member before touching the database", async () => {
    role = "member";

    expect(await updateCashCount(RECORD_ID, validInput())).toEqual({
      error: "金庫の枚数を操作する権限がありません",
    });
    expect(db.calls).toHaveLength(0);
  });

  it("rejects a malformed id and invalid input without writing", async () => {
    expect(await updateCashCount("not-a-uuid", validInput())).toEqual({ error: "入力データが不正です" });
    expect(await updateCashCount(RECORD_ID, validInput({ countedOn: "" }))).toHaveProperty("error");
    expect(db.calls).toHaveLength(0);
  });

  it("reports a missing row when nothing was updated", async () => {
    writeResult = { data: [], error: null };

    expect(await updateCashCount(RECORD_ID, validInput())).toEqual({ error: "対象の記録が見つかりません" });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("reports an unexpected database error with a generic message", async () => {
    writeResult = { data: null, error: { code: "XX000", message: "boom" } };

    expect(await updateCashCount(RECORD_ID, validInput())).toEqual({ error: "金庫の枚数の更新に失敗しました" });
    expect(reportError).toHaveBeenCalledTimes(1);
  });
});

describe("deleteCashCount", () => {
  it.each(["admin", "accounting"] as const)("lets %s delete a row by id", async (who) => {
    role = who;

    const result = await deleteCashCount(RECORD_ID);

    expect(result).toEqual({ success: true });
    const [write] = cashCountWrites();
    expect(write).toMatchObject({ op: "delete" });
    expect(eqValue(write as QueryCall, "id")).toBe(RECORD_ID);
  });

  it.each(["chair", "member"] as const)("denies %s before touching the database", async (who) => {
    role = who;

    expect(await deleteCashCount(RECORD_ID)).toEqual({ error: "金庫の枚数を操作する権限がありません" });
    expect(db.calls).toHaveLength(0);
  });

  it("rejects a malformed id", async () => {
    expect(await deleteCashCount("1")).toEqual({ error: "入力データが不正です" });
    expect(db.calls).toHaveLength(0);
  });

  it("reports a missing row when nothing was deleted", async () => {
    writeResult = { data: [], error: null };

    expect(await deleteCashCount(RECORD_ID)).toEqual({ error: "対象の記録が見つかりません" });
  });

  it("reports an unexpected database error with a generic message", async () => {
    writeResult = { data: null, error: { code: "XX000", message: "boom" } };

    expect(await deleteCashCount(RECORD_ID)).toEqual({ error: "金庫の枚数の削除に失敗しました" });
    expect(reportError).toHaveBeenCalledTimes(1);
  });
});
