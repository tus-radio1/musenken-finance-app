import { beforeEach, describe, expect, it, vi } from "vitest";
import { revalidatePath } from "next/cache";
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

const APPLICANT_ID = "11111111-1111-4111-8111-111111111111";
const OTHER_USER_ID = "22222222-2222-4222-8222-222222222222";
const ITEM_ID = "33333333-3333-4333-8333-333333333333";

// Keys a client must never be able to set through these actions.
const PRIVILEGED_KEYS = {
  status: "approved",
  approved_amount: 999999,
  actual_amount: 999999,
  applicant_id: OTHER_USER_ID,
  fiscal_year_id: 1999,
  deleted_at: "2026-01-01T00:00:00.000Z",
};

let itemStatus: string;
let itemOwner: string;
let isAccounting: boolean;
// Status seen by the write; differs from itemStatus to simulate a concurrent change.
let statusAtWrite: string | null;
let applicantMutationError: { code: string; message: string } | null;
let malformedStatusRpcResult: boolean;

function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "set_subsidy_status" && call.op === "rpc") {
    if (malformedStatusRpcResult) return { data: { applied: true } };
    const args = call.payload as { p_expected_from: string; p_expected_version: number; p_to: string; p_dry_run: boolean };
    if (args.p_to === "rejected" && args.p_expected_from !== "accounting_received") {
      return { error: { code: "42501", message: "subsidy_rejected_from_invalid" } };
    }
    return { data: {
      schema_version: 1,
      id: ITEM_ID,
      ledger_mode: "legacy_virtual",
      from: args.p_expected_from,
      to: args.p_to,
      version: args.p_expected_version,
      result_version: args.p_expected_version + (args.p_dry_run ? 1 : 1),
      class: "warn",
      can_execute: true,
      dry_run: args.p_dry_run,
      applied: !args.p_dry_run,
      idempotent: false,
      reason_required: true,
      effective_approved_amount: 0,
      effects: {
        transactions: "unchanged", amount_fields: "preserved", receipt_fields: "preserved",
        filing_locked_before: false, filing_locked_after: false, legacy_ledger_may_change: true,
      },
      warnings: ["legacy_ledger_recalculated", "transactions_preserved"],
      blockers: [],
    } };
  }
  if (call.table === "update_own_subsidy_item" && call.op === "rpc") {
    if (applicantMutationError) return { data: null, error: applicantMutationError };
    if (statusAtWrite && statusAtWrite !== itemStatus) {
      return { data: null, error: { code: "P0002", message: "stale status" } };
    }
    const patch = (call.payload as { p_patch: Record<string, unknown> }).p_patch;
    return {
      data: {
        id: ITEM_ID,
        old_receipt_url: null,
        old_evidence_url: null,
        new_receipt_url: patch.receipt_url ?? null,
        new_evidence_url: patch.evidence_url ?? null,
      },
    };
  }
  if (call.table === "subsidy_items" && call.op === "select") {
    return { data: { status: itemStatus, applicant_id: itemOwner } };
  }
  if (call.table === "subsidy_items" && call.op === "update") {
    const statusFilter = eqValue(call, "status");
    const matches =
      statusFilter === undefined || statusFilter === (statusAtWrite ?? itemStatus);
    return { data: matches ? [{ id: ITEM_ID, version: 4 }] : [] };
  }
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
vi.mock("@/utils/supabase/server", () => ({
  createClient: vi.fn(async () => userDb.client),
  createAdminClient: vi.fn(() => adminDb.client),
}));
vi.mock("@/lib/auth/context", () => {
  const context = () => ({
    supabase: userDb.client,
    user: { id: APPLICANT_ID },
    userId: APPLICANT_ID,
    profileId: APPLICANT_ID,
    studentNumber: null,
  });
  return {
    resolveAuthContext: vi.fn(async () => ({ ok: true, context: context() })),
    resolveAuthWithRoles: vi.fn(async () => ({
      ok: true,
      context: context(),
      access: {
        roles: [],
        isTier7: false,
        isAdmin: false,
        hasAccountingRole: isAccounting,
        canManageMembers: isAccounting,
        groupRoleTypes: {},
      },
    })),
  };
});

const { updateMySubsidyItem } = await import(
  "@/app/(authenticated)/subsidies/actions"
);
const { updateSubsidyItem } = await import(
  "@/app/(authenticated)/subsidies/manage/actions"
);
const { updateSubsidyStatus } = await import(
  "@/app/(authenticated)/subsidies/manage/actions"
);

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function updatePayloads(db: ReturnType<typeof createSupabaseMock>) {
  return writesTo(db.calls, "subsidy_items")
    .filter((c) => c.op === "update")
    .map((c) => c.payload as Record<string, unknown>);
}

function expectNoPrivilegedKeys(payload: Record<string, unknown>) {
  for (const key of Object.keys(PRIVILEGED_KEYS)) {
    expect(payload).not.toHaveProperty(key);
  }
}

// Server Action arguments arrive untyped from the network; cast to bypass TS.
type MyUpdateValues = Parameters<typeof updateMySubsidyItem>[1];
type ManageUpdates = Parameters<typeof updateSubsidyItem>[1];

beforeEach(() => {
  vi.mocked(revalidatePath).mockClear();
  vi.spyOn(console, "error").mockImplementation(() => {});
  itemStatus = "pending";
  itemOwner = APPLICANT_ID;
  isAccounting = true;
  statusAtWrite = null;
  applicantMutationError = null;
  malformedStatusRpcResult = false;
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);
});

// ---------------------------------------------------------------------------
// updateMySubsidyItem (applicant, operator JWT RPC)
// ---------------------------------------------------------------------------

describe("updateMySubsidyItem", () => {
  it("drops privileged keys smuggled into a pending update", async () => {
    const values = { name: "New name", ...PRIVILEGED_KEYS } as MyUpdateValues;

    const result = await updateMySubsidyItem(ITEM_ID, values);

    expect(result).toEqual({ success: true });
    const [call] = userDb.calls.filter((entry) => entry.table === "update_own_subsidy_item");
    const payload = (call.payload as { p_patch: Record<string, unknown> }).p_patch;
    expect(payload).toEqual({ name: "New name" });
    expectNoPrivilegedKeys(payload);
    expect(writesTo(adminDb.calls, "subsidy_items")).toHaveLength(0);
  });

  it("writes receipt_url and remarks only for an approved item", async () => {
    itemStatus = "approved";
    const values = {
      receipt_url: `${APPLICANT_ID}/a.png`,
      remarks: "Receipt uploaded",
      name: "ignored",
      ...PRIVILEGED_KEYS,
    } as MyUpdateValues;

    const result = await updateMySubsidyItem(ITEM_ID, values);

    expect(result).toEqual({ success: true });
    expect(userDb.client.rpc).toHaveBeenCalledWith("update_own_subsidy_item", {
      p_id: ITEM_ID,
      p_expected_status: "approved",
      p_patch: { receipt_url: `${APPLICANT_ID}/a.png`, remarks: "Receipt uploaded" },
    });
    expect(writesTo(adminDb.calls, "subsidy_items")).toHaveLength(0);
  });

  it.each([
    "receipt_received",
    "receipt_submitted",
    "paid",
    "unexecuted",
    "application_rejected",
    "rejected",
    "accounting_received",
    "application_in_progress",
  ])("refuses applicant edits in %s", async (status) => {
    itemStatus = status;

    const result = await updateMySubsidyItem(ITEM_ID, {
      remarks: "should not be written",
      receipt_url: `${APPLICANT_ID}/a.png`,
    });

    expect(result).toEqual({
      error: "受付中または審査通過の申請のみ編集できます",
    });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("excludes receipt_url and formats date for a pending item", async () => {
    const result = await updateMySubsidyItem(ITEM_ID, {
      requested_amount: 1200,
      receipt_url: "receipts/a.png",
      date: new Date(2026, 3, 15),
    });

    expect(result).toEqual({ success: true });
    const [call] = userDb.calls.filter((entry) => entry.table === "update_own_subsidy_item");
    const payload = (call.payload as { p_patch: Record<string, unknown> }).p_patch;
    expect(payload).not.toHaveProperty("receipt_url");
    expect(payload.requested_amount).toBe(1200);
    expect(payload.date).toBe("2026-04-15");
    expect(writesTo(adminDb.calls, "subsidy_items")).toHaveLength(0);
  });

  it("passes the fetched status as the expected status for the locked-row RPC", async () => {
    await updateMySubsidyItem(ITEM_ID, { name: "x" });

    expect(userDb.client.rpc).toHaveBeenCalledWith("update_own_subsidy_item", expect.objectContaining({
      p_expected_status: "pending",
      p_patch: { name: "x" },
    }));
  });

  it("fails when the item was approved between the check and the write", async () => {
    statusAtWrite = "approved";

    const result = await updateMySubsidyItem(ITEM_ID, { name: "x" });

    expect(result).toEqual({
      error: "申請の状態が変更されたため更新できませんでした。再読み込みしてください",
    });
  });

  it("refuses to edit another applicant's item", async () => {
    itemOwner = OTHER_USER_ID;

    const result = await updateMySubsidyItem(ITEM_ID, { name: "x" });

    expect(result).toEqual({ error: "他人の申請は編集できません" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });
});

// ---------------------------------------------------------------------------
// updateSubsidyItem (accounting/admin, RLS write)
// ---------------------------------------------------------------------------

describe("updateSubsidyItem (manage)", () => {
  it("writes only schema-validated fields", async () => {
    const updates = {
      approved_amount: 5000,
      remarks: "ok",
      status: "approved",
      fiscal_year_id: 1999,
      deleted_at: "2026-01-01T00:00:00.000Z",
    } as ManageUpdates;

    const result = await updateSubsidyItem(ITEM_ID, updates);

    expect(result).toEqual({ success: true, version: 4 });
    expect(updatePayloads(userDb)).toEqual([
      { approved_amount: 5000, remarks: "ok" },
    ]);
  });

  it("rejects callers without accounting or admin role", async () => {
    isAccounting = false;

    const result = await updateSubsidyItem(ITEM_ID, { remarks: "x" });

    expect(result).toEqual({ error: "権限がありません" });
    expect(updatePayloads(userDb)).toHaveLength(0);
  });
});

describe("updateSubsidyStatus (manage)", () => {
  const statusInput = { id: ITEM_ID, expectedFrom: "pending", expectedVersion: 3, to: "unexecuted", reason: "支援金を受け取れないため", dryRun: false } as const;

  it("routes status changes through the audited RPC and does not touch transactions", async () => {
    const result = await updateSubsidyStatus(statusInput);

    expect(result).toMatchObject({ success: true, result: { applied: true, dry_run: false, version: 3 } });
    expect(userDb.client.rpc).toHaveBeenCalledWith("set_subsidy_status", {
      p_id: ITEM_ID, p_expected_from: "pending", p_expected_version: 3, p_to: "unexecuted",
      p_reason: "支援金を受け取れないため", p_approved_amount: undefined, p_dry_run: false,
    });
    expect(updatePayloads(userDb)).toHaveLength(0);
    expect(writesTo(userDb.calls, "transactions")).toHaveLength(0);
  });

  it("rejects a move to rejected from any status other than accounting_received", async () => {
    const result = await updateSubsidyStatus({ id: ITEM_ID, expectedFrom: "pending", expectedVersion: 3, to: "rejected", reason: "申請内容が要件外", dryRun: false });

    expect(result).toEqual({
      error: "却下にできるのは受付済の申請のみです",
      errorKey: "subsidy_rejected_from_invalid",
    });
    expect(updatePayloads(userDb)).toHaveLength(0);
  });

  it("passes current status, version, and a zero amount through dry-run", async () => {
    const result = await updateSubsidyStatus({
      id: ITEM_ID, expectedFrom: "accounting_received", expectedVersion: 9,
      to: "approved", approvedAmount: 0, dryRun: true,
    });

    expect(result).toMatchObject({ success: true, result: { dry_run: true, applied: false } });
    expect(userDb.client.rpc).toHaveBeenCalledWith("set_subsidy_status", expect.objectContaining({
      p_expected_from: "accounting_received", p_expected_version: 9, p_to: "approved",
      p_approved_amount: 0, p_dry_run: true,
    }));
    expect(writesTo(userDb.calls, "subsidy_items")).toHaveLength(0);
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("revalidates the dependent views only after a real RPC mutation", async () => {
    const result = await updateSubsidyStatus(statusInput);

    expect(result).toMatchObject({ success: true, result: { applied: true } });
    expect(revalidatePath).toHaveBeenCalledWith("/subsidies");
    expect(revalidatePath).toHaveBeenCalledWith("/subsidies/manage");
    expect(revalidatePath).toHaveBeenCalledWith("/");
    expect(revalidatePath).toHaveBeenCalledWith("/ledger");
    expect(revalidatePath).toHaveBeenCalledWith("/budget");
  });

  it("rejects invalid input before calling the RPC", async () => {
    const result = await updateSubsidyStatus({
      id: ITEM_ID, expectedFrom: "pending", expectedVersion: 0, to: "approved", dryRun: true,
    });

    expect(result).toEqual({ error: "入力データが不正です" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("rejects a non-manager before calling the RPC", async () => {
    isAccounting = false;
    const result = await updateSubsidyStatus(statusInput);

    expect(result).toEqual({ error: "権限がありません" });
    expect(userDb.client.rpc).not.toHaveBeenCalled();
  });

  it("fails closed when the RPC response does not match its runtime schema", async () => {
    malformedStatusRpcResult = true;
    const result = await updateSubsidyStatus(statusInput);

    expect(result).toMatchObject({ error: "ステータスの更新に失敗しました", errorKey: "unknown" });
    expect(revalidatePath).not.toHaveBeenCalled();
  });
});
