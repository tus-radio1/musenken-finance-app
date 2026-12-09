import { beforeEach, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { createSupabaseMock, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

const id = "11111111-1111-4111-8111-111111111111";
const executionResult = {
  schema_version: 1,
  operation: "convert_subsidy_to_linked",
  dry_run: false,
  applied: true,
  noop: false,
  operation_id: id,
  conversion_id: id,
  classification: { class: "convertible", reason: "approved_with_candidate" },
  item: {
    id, status: "approved", version: 2, ledger_mode: "linked", projected_ledger_mode: "linked",
    requested_amount: 3000, approved_amount: 2000, actual_amount: 1000, has_item_receipt: false,
  },
  legacy_virtual: { virtual_expense: 1000, virtual_income: 2000 },
  transactions: [],
  report_delta: {
    fiscal_year_id: 2026, accounting_group_id: id, expenses: -1000, pending: 0, income: -2000, remaining: -1000,
  },
  wallet_balances_unchanged: true,
  warnings: ["conversion_irreversible"],
  blockers: [],
  can_execute: true,
  reason_required: true,
  self_involved: false,
};

function resolveQuery(call: QueryCall): QueryResult {
  return call.op === "rpc" ? { data: executionResult } : {};
}

let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: async () => ({
    ok: true,
    context: { supabase: db.client, profileId: id, userId: id },
    access: buildRoleAccess([{ name: "Admin", type: "admin", accountingGroupId: null }]),
  }),
}));

const { executeSubsidyConversion } = await import("@/app/(authenticated)/subsidies/conversion-actions");

beforeEach(() => {
  db = createSupabaseMock(resolveQuery);
});

it("sends only the five report delta contract keys when executing a conversion", async () => {
  await executeSubsidyConversion({
    id,
    status: "approved",
    version: 1,
    transactions: [],
    reason: "年度内の移行",
    delta: {
      fiscal_year_id: 2026,
      accounting_group_id: id,
      expenses: -1000,
      pending: 0,
      income: -2000,
      remaining: -1000,
    },
  });

  expect(db.client.rpc).toHaveBeenCalledTimes(1);
  expect(db.client.rpc).toHaveBeenCalledWith("convert_subsidy_to_linked", expect.any(Object));
  const rpcArgs = vi.mocked(db.client.rpc).mock.calls[0][1];
  expect(rpcArgs.p_expected_report_delta).toEqual({
    fiscal_year_id: 2026,
    accounting_group_id: id,
    expenses: -1000,
    pending: 0,
    income: -2000,
  });
  expect(Object.keys(rpcArgs.p_expected_report_delta as object)).toHaveLength(5);
  expect(rpcArgs.p_dry_run).toBe(false);
});
