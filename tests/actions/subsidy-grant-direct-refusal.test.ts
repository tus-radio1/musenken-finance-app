import { beforeEach, expect, it, vi } from "vitest";
import { createSupabaseMock, writesTo } from "../helpers/supabase-mock";
import { buildRoleAccess } from "@/lib/roles/parse";

// PR7 review N1: ordinary transaction actions refuse grant rows (any grant
// history, including cancelled ones) before any direct write.
const id = "22222222-2222-4222-8222-222222222222";
let linkRows: unknown[] = [];
const db = createSupabaseMock((call) => {
  if (call.table === "subsidy_item_links") return { data: linkRows };
  return {
    data: {
      created_by: id,
      approval_status: "pending",
      transaction_kind: "income",
      accounting_group_id: id,
      amount: 1000,
      description: "支援課入金",
    },
  };
});
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/system-config", () => ({ ACCOUNTING_USER_ID_FALLBACK: "accounting", getAccountingUserId: async () => "accounting" }));
vi.mock("@/lib/receipt-storage", () => ({ removeReplacedReceipt: vi.fn(), removeUnreferencedReceipt: vi.fn() }));
vi.mock("@/utils/supabase/server", () => ({ createAdminClient: () => { throw new Error("Admin client forbidden"); } }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: async () => ({
    ok: true,
    context: { supabase: db.client, profileId: id, userId: id },
    access: buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]),
  }),
}));
const { updateTransaction, updateTransactionStatus, deleteTransaction } = await import("@/app/actions");

const GRANT_REFUSAL = "支援課入金の専用操作から変更してください";
const PURCHASE_REFUSAL = "画面を再読み込みして購入操作から実行してください";

beforeEach(() => {
  linkRows = [];
  db.calls.length = 0;
});

const actions = [
  ["updateTransaction", () => updateTransaction(id, {
    date: new Date("2026-12-08"), amount: 1000, type: "income", description: "支援課入金", accounting_group_id: id,
  })],
  ["updateTransactionStatus", () => updateTransactionStatus(id, "approved")],
  ["deleteTransaction", () => deleteTransaction(id)],
] as const;

it.each(actions)("%s refuses a grant row with the grant message and writes nothing", async (_name, action) => {
  linkRows = [{ role: "grant" }];
  expect(await action()).toEqual({ error: GRANT_REFUSAL });
  expect(writesTo(db.calls, "transactions")).toHaveLength(0);
});

it.each(actions)("%s looks up purchase and grant links of the target transaction", async (_name, action) => {
  linkRows = [{ role: "grant" }];
  await action();
  const lookup = db.calls.find((call) => call.table === "subsidy_item_links");
  expect(lookup?.op).toBe("select");
  expect(lookup?.filters).toEqual(expect.arrayContaining([
    { method: "eq", args: ["transaction_id", id] },
    { method: "in", args: ["role", ["purchase", "grant"]] },
  ]));
  expect(lookup?.filters.some((filter) => filter.method === "is")).toBe(false);
});

it.each(actions)("%s keeps the purchase message for purchase rows", async (_name, action) => {
  linkRows = [{ role: "purchase" }];
  expect(await action()).toEqual({ error: PURCHASE_REFUSAL });
  expect(writesTo(db.calls, "transactions")).toHaveLength(0);
});

it.each(actions)("%s does not apply the linked refusal to unlinked rows", async (_name, action) => {
  linkRows = [];
  const result = await action();
  expect(result).not.toEqual({ error: GRANT_REFUSAL });
  expect(result).not.toEqual({ error: PURCHASE_REFUSAL });
});
