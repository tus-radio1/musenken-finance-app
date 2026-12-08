import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  createSupabaseMock,
  eqValue,
  writesTo,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

// Writes that RLS can filter to 0 rows must not be reported as success.

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const ITEM_ID = "33333333-3333-4333-8333-333333333333";

type Actor = "member" | "accounting" | "admin" | "tier7";

function accessFor(actor: Actor) {
  const roles =
    actor === "tier7"
      ? [{ name: "仮部員", type: "general", accountingGroupId: null }]
      : actor === "admin"
      ? [{ name: "Local Admin", type: "admin", accountingGroupId: null }]
      : actor === "accounting"
        ? [{ name: "会計", type: "accounting", accountingGroupId: null }]
        : [];
  const isTier7 = actor === "tier7";
  return {
    roles,
    isTier7,
    isAdmin: actor === "admin" && !isTier7,
    hasAccountingRole: actor === "accounting" && !isTier7,
    canManageMembers: actor !== "member" && !isTier7,
    groupRoleTypes: {},
  };
}

let actor: Actor;
// Rows the subsidy_items write reports back (RLS can filter to []).
let writtenRows: Array<{ id: string }>;
let statusRpcError: { code: string; message: string } | null;
// Error of the direct subsidy_items write (admin soft delete on /subsidies).
let itemWriteError: { code: string; message: string } | null = null;
function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "set_subsidy_status" && call.op === "rpc") {
    if (statusRpcError) return { error: statusRpcError };
    const args = call.payload as { p_expected_from: string; p_expected_version: number; p_to: string; p_dry_run: boolean };
    return { data: {
      schema_version: 1, id: ITEM_ID, ledger_mode: "legacy_virtual",
      from: args.p_expected_from, to: args.p_to, version: args.p_expected_version,
      result_version: args.p_expected_version + (args.p_dry_run ? 1 : 1),
      class: "allow", can_execute: true, dry_run: args.p_dry_run,
      applied: !args.p_dry_run, idempotent: false, reason_required: false,
      effective_approved_amount: null,
      effects: { transactions: "unchanged", amount_fields: "preserved", receipt_fields: "preserved", filing_locked_before: false, filing_locked_after: false, legacy_ledger_may_change: true },
      warnings: ["legacy_ledger_recalculated"], blockers: [],
    } };
  }
  if (call.table === "subsidy_items" && call.op === "select") {
    return {
      data: {
        status: "pending",
        applicant_id: ACTOR_ID,
        receipt_url: null,
        evidence_url: null,
      },
    };
  }
  if (call.table === "soft_delete_subsidy_item") return { data: writtenRows[0]?.id ?? null };
  if (call.table === "subsidy_items" && itemWriteError) return { error: itemWriteError };
  if (call.table === "subsidy_items") return { data: writtenRows };
  return { error: null };
}

let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

// ---------------------------------------------------------------------------
// Module mocks
// ---------------------------------------------------------------------------

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({
  revalidatePath: vi.fn(),
  unstable_cache: (fn: unknown) => fn,
}));
vi.mock("@/lib/system-config", () => ({
  getAccountingUserIdSync: vi.fn(() => null),
}));
vi.mock("@/lib/receipt-storage", () => ({
  removeReplacedReceipt: vi.fn(async () => undefined),
}));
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

const { deleteMySubsidyItem, updateMySubsidyItem } = await import(
  "@/app/(authenticated)/subsidies/actions"
);
const { updateSubsidyStatus, updateSubsidyItem, deleteSubsidyItem } =
  await import("@/app/(authenticated)/subsidies/manage/actions");

beforeEach(() => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  actor = "accounting";
  writtenRows = [];
  statusRpcError = null;
  itemWriteError = null;
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);
});

describe("0-row subsidy writes", () => {
  it("rejects Tier 7 subsidy edits and deletes before querying or writing rows", async () => {
    actor = "tier7";

    const edit = await updateMySubsidyItem(ITEM_ID, { remarks: "forbidden" });
    const remove = await deleteMySubsidyItem(ITEM_ID);

    expect(edit).toHaveProperty("error");
    expect(remove).toHaveProperty("error");
    expect(writesTo(userDb.calls, "subsidy_items")).toHaveLength(0);
    expect(userDb.calls.filter((call) => call.table === "subsidy_items")).toHaveLength(0);
  });

  // Bug (item 6): no owner DELETE policy, so the hard delete removed nothing.
  it("deleteMySubsidyItem reports an error when nothing was deleted", async () => {
    actor = "member";

    const result = await deleteMySubsidyItem(ITEM_ID);

    expect(result).toHaveProperty("error");
  });

  it("deleteMySubsidyItem maps the PR6c linked delete guard for an admin soft delete", async () => {
    actor = "admin";
    itemWriteError = { code: "42501", message: "subsidy_item_linked_delete_locked" };

    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({
      error: "購入や入金が紐付いている申請は削除できません。実際に支出した購入は「未執行」にしてください。誤って紐付けた購入の場合だけ、購入を削除するか、管理者に紐付けの訂正を依頼してください",
    });
    itemWriteError = { code: "42501", message: "something else" };
    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({ error: "申請の削除に失敗しました" });
  });

  it("updateSubsidyStatus reports an RPC failure without attempting a direct write", async () => {
    statusRpcError = { code: "55000", message: "subsidy_status_conflict" };
    const result = await updateSubsidyStatus({ id: ITEM_ID, expectedFrom: "pending", expectedVersion: 2, to: "approved", dryRun: false });

    expect(result).toMatchObject({ error: "申請が更新されています。再読み込みして確認し直してください", errorKey: "subsidy_status_conflict" });
    expect(userDb.client.rpc).toHaveBeenCalledWith("set_subsidy_status", expect.any(Object));
    expect(writesTo(userDb.calls, "subsidy_items")).toHaveLength(0);
  });

  it("updateSubsidyItem reports an error when no row was updated", async () => {
    const result = await updateSubsidyItem(ITEM_ID, { name: "Renamed" });

    expect(result).toHaveProperty("error");
  });

  it("deleteSubsidyItem reports an error when the RPC returns no row", async () => {
    actor = "admin";

    const result = await deleteSubsidyItem(ITEM_ID);

    expect(result).toHaveProperty("error");
  });
});

describe("successful subsidy writes", () => {
  it("lets an applicant hard-delete their own pending item", async () => {
    actor = "member";
    writtenRows = [{ id: ITEM_ID }];

    const result = await deleteMySubsidyItem(ITEM_ID);

    expect(result).toEqual({ success: true });
    const [del] = writesTo(userDb.calls, "subsidy_items");
    expect(del.op).toBe("delete");
    expect(eqValue(del, "applicant_id")).toBe(ACTOR_ID);
    expect(eqValue(del, "status")).toBe("pending");
  });

  it("reports success after the status RPC applies a change", async () => {
    writtenRows = [{ id: ITEM_ID }];

    const result = await updateSubsidyStatus({ id: ITEM_ID, expectedFrom: "pending", expectedVersion: 2, to: "approved", dryRun: false });

    expect(result).toMatchObject({ success: true, result: { applied: true } });
    expect(userDb.client.rpc).toHaveBeenCalledWith("set_subsidy_status", expect.any(Object));
    expect(writesTo(userDb.calls, "subsidy_items")).toHaveLength(0);
  });
});

describe("updateSubsidyStatus to unexecuted", () => {
  it.each(["accounting", "admin"] as const)(
    "changes status for %s and keeps linked transaction rows",
    async (role) => {
      actor = role;
      writtenRows = [{ id: ITEM_ID }];

      const result = await updateSubsidyStatus({ id: ITEM_ID, expectedFrom: "pending", expectedVersion: 2, to: "unexecuted", reason: "利用しません", dryRun: false });

      expect(result).toMatchObject({ success: true, result: { applied: true } });
      expect(userDb.client.rpc).toHaveBeenCalledWith("set_subsidy_status", expect.objectContaining({ p_to: "unexecuted", p_reason: "利用しません" }));
      expect(writesTo(userDb.calls, "subsidy_items")).toHaveLength(0);
      expect(userDb.calls.filter((call) => call.table === "transactions")).toHaveLength(0);
    },
  );
});

describe("accounting soft delete", () => {
  it("reports RPC failures", async () => {
    userDb = createSupabaseMock(() => ({ error: { message: "db down" } }));
    expect(await deleteSubsidyItem(ITEM_ID)).toEqual({ error: "申請の削除に失敗しました" });
  });

  it.each(["accounting", "admin"] as const)("soft-deletes as %s", async (role) => {
    actor = role;
    writtenRows = [{ id: ITEM_ID }];
    expect(await deleteSubsidyItem(ITEM_ID)).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("soft_delete_subsidy_item", { p_id: ITEM_ID });
  });

  it("denies a member before writing", async () => {
    actor = "member";
    expect(await deleteSubsidyItem(ITEM_ID)).toEqual({ error: "権限がありません" });
    expect(userDb.calls).toHaveLength(0);
  });

  it("reports a zero-row accounting soft delete", async () => {
    expect(await deleteSubsidyItem(ITEM_ID)).toHaveProperty("error");
  });
});
