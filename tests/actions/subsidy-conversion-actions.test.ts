import { beforeEach, expect, it, vi } from "vitest";
import { revalidatePath } from "next/cache";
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
  if (call.op !== "rpc") return {};
  const dryRun = (call.payload as { p_dry_run?: boolean }).p_dry_run === true;
  return { data: dryRun ? { ...executionResult, dry_run: true, applied: false, operation_id: null, conversion_id: null } : executionResult };
}

let db: ReturnType<typeof createSupabaseMock>;
let access = buildRoleAccess([{ name: "Admin", type: "admin", accountingGroupId: null }]);

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: async () => ({
    ok: true,
    context: { supabase: db.client, profileId: id, userId: id },
    access,
  }),
}));

const { executeSubsidyConversion, previewSubsidyConversion } = await import("@/app/(authenticated)/subsidies/conversion-actions");

beforeEach(() => {
  db = createSupabaseMock(resolveQuery);
  access = buildRoleAccess([{ name: "Admin", type: "admin", accountingGroupId: null }]);
  vi.clearAllMocks();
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

it.each([
  ["Tier 7", { ...buildRoleAccess([{ name: "Admin", type: "admin", accountingGroupId: null }]), isTier7: true }],
  ["non-manager", buildRoleAccess([])],
])("refuses %s before making an RPC call", async (_label, roleAccess) => {
  access = roleAccess;
  await executeSubsidyConversion({
    id, status: "approved", version: 1, transactions: [], reason: "年度内の移行", delta,
  });
  expect(db.client.rpc).not.toHaveBeenCalled();
});

const delta = { fiscal_year_id: 2026, accounting_group_id: id, expenses: -1000, pending: 0, income: -2000, remaining: -1000 };

it("does not revalidate pages after a dry run", async () => {
  const result = await previewSubsidyConversion({ id, status: "approved", version: 1, transactions: [], reason: "年度内の移行" });
  expect(result).toHaveProperty("data.dry_run", true);
  expect(revalidatePath).not.toHaveBeenCalled();
});

it("revalidates the seven affected paths after an applied conversion", async () => {
  await executeSubsidyConversion({ id, status: "approved", version: 1, transactions: [], reason: "年度内の移行", delta });
  expect(revalidatePath).toHaveBeenCalledTimes(7);
  for (const path of ["/subsidies", "/subsidies/manage", "/subsidies/manage/conversion", "/applications", "/ledger", "/budget", "/"]) {
    expect(revalidatePath).toHaveBeenCalledWith(path);
  }
});

it("returns the stale preview message after 55000 without retrying the RPC", async () => {
  db.client.rpc.mockResolvedValueOnce({ data: null, error: { code: "55000", message: "subsidy_conversion_preview_stale" } });
  const result = await executeSubsidyConversion({ id, status: "approved", version: 1, transactions: [], reason: "年度内の移行", delta });
  expect(result).toEqual({ error: "確認した時点から集計への影響が変わりました。もう一度確認してください" });
  expect(db.client.rpc).toHaveBeenCalledTimes(1);
});
