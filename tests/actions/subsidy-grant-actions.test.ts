import { beforeEach, describe, expect, it, vi } from "vitest";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { buildRoleAccess } from "@/lib/roles/parse";
import { readGrantTransaction } from "@/lib/subsidy-grant-data";
import {
  cancelSubsidyGrant,
  completeSubsidyGrantItems,
  confirmSubsidyGrant,
  createSubsidyGrant,
  fetchGrantTransaction,
  voidSubsidyGrant,
} from "@/app/(authenticated)/subsidies/grant-actions";
import { createSupabaseMock } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({ resolveAuthWithRoles: vi.fn() }));
vi.mock("@/lib/subsidy-grant-data", () => ({ readGrantTransaction: vi.fn() }));

const TX = "11111111-1111-4111-8111-111111111111";
const ITEM = "22222222-2222-4222-8222-222222222222";
const GROUP = "33333333-3333-4333-8333-333333333333";
const WALLET = "44444444-4444-4444-8444-444444444444";
const ACTOR = "55555555-5555-4555-8555-555555555555";
const OPERATION = "66666666-6666-4666-8666-666666666666";
const expectedItems = [{ id: ITEM, status: "receipt_submitted" as const, version: 4 }];

function result(operation: string, overrides: Record<string, unknown> = {}) {
  const complete = operation === "complete_subsidy_grant_items";
  return {
    schema_version: 1, operation, transaction_id: complete ? null : TX, transaction_version: complete ? null : 2,
    approval_status: complete ? null : "pending", dry_run: true, applied: false, noop: false, replayed: false, operation_id: null,
    items: [{ id: ITEM, status: "receipt_submitted", version: 4, received_total: 0, pending_grant_total: 5000, correction_in_progress: false, club_burden: 7000 }],
    warnings: [], blockers: [], can_execute: true, reason_required: false, old_receipt_url: null, new_receipt_url: null,
    ...overrides,
  };
}

function applied(operation: string, overrides: Record<string, unknown> = {}) {
  return result(operation, { dry_run: false, applied: true, operation_id: OPERATION, ...overrides });
}

let rpcResponse: { data?: unknown; error?: unknown } = {};
const db = createSupabaseMock((call) => (call.op === "rpc" ? rpcResponse : {}));

function signIn(roles: { admin?: boolean; tier7?: boolean; accounting?: boolean }) {
  vi.mocked(resolveAuthWithRoles).mockResolvedValue({
    ok: true,
    context: { supabase: db.client, userId: ACTOR, profileId: ACTOR },
    access: { ...buildRoleAccess([]), isAdmin: roles.admin ?? false, isTier7: roles.tier7 ?? false, hasAccountingRole: roles.accounting ?? false },
  } as unknown as Awaited<ReturnType<typeof resolveAuthWithRoles>>);
}

const createInput = {
  transaction_id: TX,
  grant: { date: "2026-12-08", amount: 5000, accounting_group_id: GROUP, financial_account_id: WALLET, description: "支援課入金", receipt_url: null, remarks: null, reason: null },
  allocations: [{ subsidy_item_id: ITEM, allocated_amount: 5000 }],
  expected_items: expectedItems,
};
const confirmInput = {
  transaction_id: TX, expected_tx_version: 1, item_completions: [{ subsidy_item_id: ITEM, complete: false }],
  expected_items: expectedItems, reason: "  " as string | null, overpayment_confirmed: false, dry_run: true,
};
const cancelInput = { transaction_id: TX, expected_tx_version: 1, expected_items: expectedItems, reason: "金額の誤り", dry_run: true };
const completeInput = { expected_items: expectedItems, reason: "支援課の確定通知", dry_run: true };
const voidInput = { transaction_id: TX, expected_tx_version: 2, expected_items: expectedItems, reason: "重複登録", recording_error_confirmed: true, dry_run: true };

beforeEach(() => {
  vi.clearAllMocks();
  db.calls.length = 0;
  signIn({ accounting: true });
});

describe("permissions", () => {
  it.each([
    ["an applicant", {}],
    ["a Tier 7 member", { tier7: true, admin: true }],
  ])("refuses %s before any RPC", async (_label, roles) => {
    signIn(roles);
    rpcResponse = { data: result("confirm_subsidy_grant") };
    const outcome = await confirmSubsidyGrant(confirmInput);
    expect(outcome).toMatchObject({ errorKey: "subsidy_grant_permission_denied" });
    expect(db.client.rpc).not.toHaveBeenCalled();
  });

  it("allows 会計 to manage grants but keeps the void correction admin-only", async () => {
    rpcResponse = { data: result("void_subsidy_grant", { approval_status: "rejected" }) };
    expect(await voidSubsidyGrant(voidInput)).toMatchObject({ errorKey: "subsidy_grant_permission_denied" });
    expect(db.client.rpc).not.toHaveBeenCalled();
    signIn({ admin: true });
    expect(await voidSubsidyGrant(voidInput)).toMatchObject({ success: true });
    expect(db.client.rpc).toHaveBeenCalledWith("void_subsidy_grant", {
      p_transaction_id: TX, p_expected_tx_version: 2, p_expected_items: expectedItems,
      p_reason: "重複登録", p_recording_error_confirmed: true, p_dry_run: true,
    });
  });

  it("returns the sign-in failure without calling the database", async () => {
    vi.mocked(resolveAuthWithRoles).mockResolvedValue({ ok: false, error: "ログインしてください" } as unknown as Awaited<ReturnType<typeof resolveAuthWithRoles>>);
    expect(await cancelSubsidyGrant(cancelInput)).toEqual({ error: "ログインしてください" });
    expect(db.client.rpc).not.toHaveBeenCalled();
  });
});

describe("argument mapping", () => {
  it("creates with the client UUID and exact payload", async () => {
    rpcResponse = { data: applied("create_subsidy_grant") };
    expect(await createSubsidyGrant(createInput)).toMatchObject({ success: true });
    expect(db.client.rpc).toHaveBeenCalledWith("create_subsidy_grant", {
      p_transaction_id: TX, p_grant: createInput.grant, p_allocations: createInput.allocations, p_expected_items: expectedItems,
    });
  });

  it("omits a blank confirmation reason and sends the explicit completion flags", async () => {
    rpcResponse = { data: result("confirm_subsidy_grant") };
    await confirmSubsidyGrant(confirmInput);
    expect(db.client.rpc).toHaveBeenCalledWith("confirm_subsidy_grant", {
      p_transaction_id: TX, p_expected_tx_version: 1, p_item_completions: [{ subsidy_item_id: ITEM, complete: false }],
      p_expected_items: expectedItems, p_overpayment_confirmed: false, p_dry_run: true,
    });
    await confirmSubsidyGrant({ ...confirmInput, reason: " 一部のみ " });
    expect(vi.mocked(db.client.rpc).mock.calls[1][1]).toMatchObject({ p_reason: "一部のみ" });
  });

  it("maps cancel and complete-existing arguments", async () => {
    rpcResponse = { data: result("cancel_subsidy_grant", { approval_status: "rejected" }) };
    await cancelSubsidyGrant(cancelInput);
    expect(db.client.rpc).toHaveBeenLastCalledWith("cancel_subsidy_grant", {
      p_transaction_id: TX, p_expected_tx_version: 1, p_expected_items: expectedItems, p_reason: "金額の誤り", p_dry_run: true,
    });
    rpcResponse = { data: result("complete_subsidy_grant_items") };
    expect(await completeSubsidyGrantItems(completeInput)).toMatchObject({ success: true });
    expect(db.client.rpc).toHaveBeenLastCalledWith("complete_subsidy_grant_items", {
      p_expected_items: expectedItems, p_reason: "支援課の確定通知", p_dry_run: true,
    });
  });

  it("refuses invalid input without calling the RPC", async () => {
    expect(await createSubsidyGrant({ ...createInput, allocations: [{ subsidy_item_id: ITEM, allocated_amount: 4999 }] }))
      .toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(await cancelSubsidyGrant({ ...cancelInput, reason: " " })).toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(db.client.rpc).not.toHaveBeenCalled();
  });
});

describe("results and revalidation", () => {
  it("does not revalidate after a dry-run", async () => {
    rpcResponse = { data: result("confirm_subsidy_grant") };
    expect(await confirmSubsidyGrant(confirmInput)).toMatchObject({ success: true, data: { dry_run: true } });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("revalidates every affected page after an applied change, including a replayed create", async () => {
    rpcResponse = { data: applied("create_subsidy_grant", { replayed: true }) };
    const outcome = await createSubsidyGrant(createInput);
    expect(outcome).toMatchObject({ success: true, data: { replayed: true } });
    for (const path of ["/subsidies", "/subsidies/manage", "/applications", "/ledger", "/budget", "/"]) {
      expect(revalidatePath).toHaveBeenCalledWith(path);
    }
  });

  it("maps a contract error and marks only an unknown failure of a real write as uncertain", async () => {
    rpcResponse = { error: { code: "55000", message: "subsidy_grant_conflict" } };
    expect(await confirmSubsidyGrant({ ...confirmInput, dry_run: false })).toMatchObject({ errorKey: "subsidy_grant_conflict", uncertain: false });
    rpcResponse = { error: { code: "XX000", message: "boom" } };
    expect(await confirmSubsidyGrant({ ...confirmInput, dry_run: false })).toMatchObject({ errorKey: "unknown", uncertain: true });
    expect(await confirmSubsidyGrant(confirmInput)).toMatchObject({ errorKey: "unknown", uncertain: false });
  });

  it.each([
    ["42501", "receipt_not_owned", "自分でアップロードした書類だけ添付できます"],
    ["23514", "receipt_object_missing", "添付する書類が見つかりません。もう一度アップロードしてください"],
    ["23514", "receipt_object_invalid", "書類の形式またはサイズが正しくありません"],
    ["23514", "receipt_upload_unverified", "書類のアップロードが完了していません。もう一度アップロードしてください"],
  ])("shows the Japanese receipt message for %s %s when creating a grant", async (code, message, expected) => {
    rpcResponse = { error: { code, message } };
    expect(await createSubsidyGrant(createInput)).toEqual({ error: expected });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("treats a malformed or mismatched result of a real write as uncertain", async () => {
    rpcResponse = { data: { ...applied("cancel_subsidy_grant"), schema_version: 2 } };
    expect(await cancelSubsidyGrant({ ...cancelInput, dry_run: false })).toMatchObject({ errorKey: "unknown", uncertain: true });
    rpcResponse = { data: applied("confirm_subsidy_grant") };
    expect(await cancelSubsidyGrant({ ...cancelInput, dry_run: false })).toMatchObject({ uncertain: true });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("treats a thrown create request as uncertain so the same UUID can be resent", async () => {
    vi.mocked(db.client.rpc).mockRejectedValueOnce(new Error("network"));
    expect(await createSubsidyGrant(createInput)).toMatchObject({ errorKey: "unknown", uncertain: true });
  });
});

describe("fetchGrantTransaction", () => {
  it("returns the freshly read grant", async () => {
    const entry = { transactionId: TX, state: "pending" };
    vi.mocked(readGrantTransaction).mockResolvedValue(entry as never);
    expect(await fetchGrantTransaction(TX)).toEqual({ entry });
  });

  it("reports not found, invalid ids, read failures and missing permission as errors", async () => {
    vi.mocked(readGrantTransaction).mockResolvedValue(null);
    expect(await fetchGrantTransaction(TX)).toEqual({ error: "対象の入金が見つかりません" });
    expect(await fetchGrantTransaction("not-a-uuid")).toHaveProperty("error");
    vi.mocked(readGrantTransaction).mockRejectedValue(new Error("db"));
    expect(await fetchGrantTransaction(TX)).toHaveProperty("error");
    signIn({});
    expect(await fetchGrantTransaction(TX)).toHaveProperty("error");
    expect(readGrantTransaction).toHaveBeenCalledTimes(2);
  });
});
