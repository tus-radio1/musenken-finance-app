import { beforeEach, describe, expect, it, vi } from "vitest";
import { createSupabaseMock, writesTo, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

// Applicant edits and deletes of an own 受付中 item that purchases are linked to (issue #215).

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const ITEM_ID = "33333333-3333-4333-8333-333333333333";
const GROUP_ID = "44444444-4444-4444-8444-444444444444";
const OTHER_GROUP_ID = "55555555-5555-4555-8555-555555555555";

const GROUP_LOCKED = "購入が紐付いている申請の会計グループは変更できません";
const DELETE_BLOCKED = "経費申請が紐付いているため削除できません。経費申請の内訳から外すか、経費申請を取り下げてください";

let linkRows: { id: string }[];
let linksError: { code: string; message: string } | null;
let ledgerMode: string;
let rpcError: { code: string; message: string } | null;
let deleteError: { code: string; message: string } | null;
let deleted: { id: string }[];

function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "subsidy_item_links") return linksError ? { error: linksError } : { data: linkRows };
  if (call.table === "update_own_subsidy_item") {
    if (rpcError) return { data: null, error: rpcError };
    return { data: { id: ITEM_ID, old_receipt_url: null, old_evidence_url: null, new_receipt_url: null, new_evidence_url: null } };
  }
  if (call.table === "subsidy_items" && call.op === "select") {
    return { data: { status: "pending", applicant_id: ACTOR_ID, receipt_url: null, evidence_url: null, ledger_mode: ledgerMode, accounting_group_id: GROUP_ID } };
  }
  if (call.table === "subsidy_items" && call.op === "delete") return deleteError ? { error: deleteError } : { data: deleted };
  return { error: null };
}

let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn(), unstable_cache: (fn: unknown) => fn }));
vi.mock("@/lib/system-config", () => ({}));
vi.mock("@/lib/receipt-storage", () => ({ removeReplacedReceipt: vi.fn(async () => undefined) }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: vi.fn(async () => ({
    ok: true,
    context: { supabase: db.client, user: { id: ACTOR_ID }, userId: ACTOR_ID, profileId: ACTOR_ID, studentNumber: null },
    access: { roles: [], isTier7: false, isAdmin: false, hasAccountingRole: false, canManageMembers: false, groupRoleTypes: {} },
  })),
}));

const { deleteMySubsidyItem, updateMySubsidyItem } = await import("@/app/(authenticated)/subsidies/actions");

beforeEach(() => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  db = createSupabaseMock(resolveQuery);
  linkRows = [{ id: "link" }];
  linksError = null;
  ledgerMode = "linked";
  rpcError = null;
  deleteError = null;
  deleted = [{ id: ITEM_ID }];
});

describe("deleteMySubsidyItem with purchase links", () => {
  it("answers with the clear message before deleting when a purchase is linked", async () => {
    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({ error: DELETE_BLOCKED });
    expect(writesTo(db.calls, "subsidy_items")).toHaveLength(0);
  });

  it("deletes an item without links", async () => {
    linkRows = [];
    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({ success: true });
    expect(writesTo(db.calls, "subsidy_items")).toHaveLength(1);
  });

  it("fails closed without deleting when the links cannot be read", async () => {
    linksError = { code: "XX000", message: "boom" };
    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({ error: "申請の削除に失敗しました" });
    expect(writesTo(db.calls, "subsidy_items")).toHaveLength(0);
  });

  it("maps the FK violation of a link created after the pre-check to the same message", async () => {
    linkRows = [];
    deleteError = { code: "23503", message: 'update or delete on table "subsidy_items" violates foreign key constraint "subsidy_item_links_subsidy_item_id_fkey" on table "subsidy_item_links"' };
    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({ error: DELETE_BLOCKED });
  });

  it("keeps the generic message for any other FK violation", async () => {
    linkRows = [];
    deleteError = { code: "23503", message: 'violates foreign key constraint "something_else_fkey"' };
    expect(await deleteMySubsidyItem(ITEM_ID)).toEqual({ error: "申請の削除に失敗しました" });
  });
});

describe("updateMySubsidyItem on an item with purchase links", () => {
  it("refuses a group change before calling the RPC", async () => {
    expect(await updateMySubsidyItem(ITEM_ID, { accounting_group_id: OTHER_GROUP_ID })).toEqual({ error: GROUP_LOCKED });
    expect(db.calls.some((call) => call.table === "update_own_subsidy_item")).toBe(false);
  });

  it("lets the applicant change the 申請額 and keep the group", async () => {
    expect(await updateMySubsidyItem(ITEM_ID, { requested_amount: 13000, accounting_group_id: GROUP_ID })).toEqual({ success: true });
    const rpc = db.calls.find((call) => call.table === "update_own_subsidy_item");
    expect((rpc?.payload as { p_patch: Record<string, unknown> }).p_patch).toMatchObject({ requested_amount: 13000 });
    expect(db.calls.some((call) => call.table === "subsidy_item_links")).toBe(false);
  });

  it("does not look at links for a legacy item or an item without links", async () => {
    ledgerMode = "legacy_virtual";
    expect(await updateMySubsidyItem(ITEM_ID, { accounting_group_id: OTHER_GROUP_ID })).toEqual({ success: true });
    ledgerMode = "linked";
    linkRows = [];
    expect(await updateMySubsidyItem(ITEM_ID, { accounting_group_id: OTHER_GROUP_ID })).toEqual({ success: true });
  });

  it("fails closed when the links cannot be read", async () => {
    linksError = { code: "XX000", message: "boom" };
    expect(await updateMySubsidyItem(ITEM_ID, { accounting_group_id: OTHER_GROUP_ID })).toEqual({ error: "申請情報の更新に失敗しました" });
  });

  it("maps the RPC's linked-content lock to the applicant-facing message", async () => {
    linkRows = [];
    rpcError = { code: "42501", message: "subsidy_item_linked_content_locked" };
    expect(await updateMySubsidyItem(ITEM_ID, { accounting_group_id: OTHER_GROUP_ID })).toEqual({ error: GROUP_LOCKED });
  });
});
