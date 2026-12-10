import { beforeEach, expect, it, vi } from "vitest";
import { createSupabaseMock, writesTo } from "../helpers/supabase-mock";
import { buildRoleAccess } from "@/lib/roles/parse";
const id = "11111111-1111-4111-8111-111111111111";
let failed = false;
const db = createSupabaseMock((call) => call.table === "subsidy_item_links" ? failed ? { error: { message: "database unavailable" } } : { data: [{ id }] } : { data: { created_by: id, approval_status: "pending", transaction_kind: "expense", accounting_group_id: id } });
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/system-config", () => ({ ACCOUNTING_USER_ID_FALLBACK: "accounting", getAccountingUserId: async () => "accounting" }));
vi.mock("@/lib/receipt-storage", () => ({ removeReplacedReceipt: vi.fn(), removeUnreferencedReceipt: vi.fn() }));
vi.mock("@/utils/supabase/server", () => ({ createAdminClient: () => { throw new Error("Admin client forbidden"); } }));
vi.mock("@/lib/auth/context", () => ({ resolveAuthWithRoles: async () => ({ ok: true, context: { supabase: db.client, profileId: id, userId: id }, access: buildRoleAccess([{ name: "Admin", type: "admin", accountingGroupId: null }]) }) }));
const { updateTransaction, updateTransactionStatus, deleteTransaction } = await import("@/app/actions");
beforeEach(() => { failed = false; db.calls.length = 0; });
const actions = [
  () => updateTransaction(id, { date: new Date("2026-12-08"), amount: 1000, type: "expense", description: "test", accounting_group_id: id }),
  () => updateTransactionStatus(id, "approved"), () => deleteTransaction(id),
];
it.each(actions)("refuses linked rows before a direct write", async (action) => {
  expect(await action()).toEqual({ error: "画面を再読み込みして購入操作から実行してください" });
  expect(writesTo(db.calls, "transactions")).toHaveLength(0);
});
it.each(actions)("fails closed on a links lookup error", async (action) => {
  failed = true;
  expect(await action()).toEqual({ error: "紐付け情報の取得に失敗しました。再読み込みしてください" });
  expect(writesTo(db.calls, "transactions")).toHaveLength(0);
});
