import { beforeEach, describe, expect, it, vi } from "vitest";
import { getAccountingUserId } from "@/lib/system-config";
import {
  createSupabaseMock,
  eqValue,
  hasFilter,
  writesTo,
  type QueryCall,
  type QueryResult,
} from "../helpers/supabase-mock";

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const OTHER_USER_ID = "22222222-2222-4222-8222-222222222222";
const TX_ID = "33333333-3333-4333-8333-333333333333";
const FINANCIAL_ACCOUNT_ID = "44444444-4444-4444-8444-444444444444";
const BANK_ACCOUNT_ID = "55555555-5555-4555-8555-555555555555";
const INACTIVE_ACCOUNT_ID = "66666666-6666-4666-8666-666666666666";
const UNKNOWN_ACCOUNT_ID = "77777777-7777-4777-8777-777777777777";

// G1 / G2 are restricted (type "leader") groups, OPEN is visible to everyone,
// CLUB is the club-wide ledger.
const G1 = "a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1";
const G2 = "b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2";
const G3 = "c3c3c3c3-c3c3-4c3c-8c3c-c3c3c3c3c3c3";
const OPEN = "d4d4d4d4-d4d4-4d4d-8d4d-d4d4d4d4d4d4";
const CLUB = "e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5";

const GROUP_TYPES: Record<string, string | null> = {
  [G1]: "leader",
  [G2]: "leader",
  [G3]: "leader",
  [OPEN]: "general",
  [CLUB]: "club",
};

const CURRENT_FY = 2026;
const PAST_FY = 2025;
const PAST_FY_DATE = new Date("2025-05-01T00:00:00+09:00");
// A date no fiscal year covers (Issue #66).
const UNCOVERED_DATE = new Date("2199-05-01T00:00:00+09:00");
const UNCOVERED_DB_DATE = "2199-05-01";

type Actor = "member" | "leader" | "accounting" | "admin" | "outsider" | "chair" | "viceChair" | "tier7";

type Role = {
  name: string;
  type: string;
  accountingGroupId: string | null;
};

const ACTOR_ROLES: Record<Actor, Role[]> = {
  chair: [{ name: "部長", type: "general", accountingGroupId: null }],
  viceChair: [{ name: "副部長", type: "general", accountingGroupId: null }],
  member: [{ name: "general", type: "general", accountingGroupId: G1 }],
  leader: [{ name: "leader", type: "leader", accountingGroupId: G1 }],
  accounting: [{ name: "会計", type: "accounting", accountingGroupId: null }],
  admin: [{ name: "Local Admin", type: "admin", accountingGroupId: null }],
  outsider: [{ name: "general", type: "general", accountingGroupId: G2 }],
  tier7: [{ name: "仮部員", type: "general", accountingGroupId: null }],
};

function accessFor(actor: Actor) {
  const roles = ACTOR_ROLES[actor];
  const isTier7 = actor === "tier7";
  const groupRoleTypes: Record<string, string[]> = {};
  for (const r of roles) {
    if (r.accountingGroupId) {
      groupRoleTypes[r.accountingGroupId] = [
        ...(groupRoleTypes[r.accountingGroupId] ?? []),
        r.type,
      ];
    }
  }
  const isAdmin = !isTier7 && roles.some((r) => r.type === "admin");
  const hasAccountingRole = !isTier7 && roles.some((r) => r.name === "会計");
  return {
    roles,
    isTier7,
    isAdmin,
    hasAccountingRole,
    canManageMembers: isAdmin || hasAccountingRole,
    groupRoleTypes,
  };
}

type TxRow = {
  transaction_kind?: string;
  accounting_group_id: string;
  created_by: string;
  approval_status: string;
  approved_by: string | null;
  approved_at: string | null;
  rejected_reason: string | null;
  amount: number;
  receipt_url: string | null;
  description: string;
  fiscal_year_id: number;
  financial_account_id: string;
};

let actor: Actor;
let tx: TxRow;
// Rows the UPDATE / DELETE on transactions reports back (RLS can filter to []).
let writtenRows: Array<{ id: string }>;
let transactionUpdateError: string | null;
let transactionUpdateErrorCode: string | undefined;

function resolveQuery(call: QueryCall): QueryResult {
  switch (call.table) {
    case "transactions":
      if (call.op === "select") return { data: tx };
      if (call.op === "update" || call.op === "delete") {
        if (call.op === "update" && transactionUpdateError) {
          return { error: { message: transactionUpdateError, code: transactionUpdateErrorCode } };
        }
        return { data: writtenRows };
      }
      return { error: null };
    case "accounting_groups": {
      const id = eqValue(call, "id") as string;
      return id in GROUP_TYPES
        ? { data: { id, type: GROUP_TYPES[id] } }
        : { data: null };
    }
    case "fiscal_years": {
      const year = eqValue(call, "year");
      if (typeof year === "number") {
        return { data: { year, is_current: year === CURRENT_FY } };
      }
      // Date lookup (start_date <= date): fiscal years start on April 1st.
      const date = call.filters.find((f) => f.method === "lte")?.args[1];
      if (typeof date === "string") {
        const [y, m] = date.split("-").map(Number);
        const fy = m >= 4 ? y : y - 1;
        return { data: { year: fy, is_current: fy === CURRENT_FY } };
      }
      return { data: { year: CURRENT_FY, is_current: true } };
    }
    case "financial_accounts": {
      const id = eqValue(call, "id") as string | undefined;
      if (id) {
        if (id === INACTIVE_ACCOUNT_ID) return { data: { id, is_active: false } };
        if (id === FINANCIAL_ACCOUNT_ID || id === BANK_ACCOUNT_ID) {
          return { data: { id, is_active: true } };
        }
        return { data: null };
      }
      return { data: { id: FINANCIAL_ACCOUNT_ID } };
    }
    default:
      return { error: null };
  }
}

let userDb: ReturnType<typeof createSupabaseMock>;
let adminDb: ReturnType<typeof createSupabaseMock>;

// ---------------------------------------------------------------------------
// Module mocks
// ---------------------------------------------------------------------------

vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("next/cache", () => ({
  revalidatePath: vi.fn(),
  unstable_cache: (fn: unknown) => fn,
}));
vi.mock("@/lib/system-config", () => ({
  getAccountingUserId: vi.fn(async () => "00000000-0000-4000-8000-000000000000"),
}));
vi.mock("@/lib/receipt-storage", () => ({
  removeUnreferencedReceipt: vi.fn(async () => false),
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

const {
  createTransaction,
  updateTransactionStatus,
  updateTransaction,
  deleteTransaction,
} = await import("@/app/actions");
const { removeUnreferencedReceipt } = await import("@/lib/receipt-storage");
const {
  REJECTED_REASON_MAX_LENGTH,
  REJECTED_REASON_REQUIRED_ERROR,
  REJECTED_REASON_TOO_LONG_ERROR,
} = await import("@/lib/rejected-reason");

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function txWrites(op: "insert" | "update" | "delete") {
  return writesTo(userDb.calls, "transactions").filter((c) => c.op === op);
}

/** Date lookups on fiscal_years for `date` resolve to `result`. */
function failFiscalYearLookupFor(date: string, result: QueryResult) {
  userDb = createSupabaseMock((call) =>
    call.table === "fiscal_years" &&
    call.filters.some((f) => f.method === "lte" && f.args[1] === date)
      ? result
      : resolveQuery(call),
  );
}

// PostgREST answer of `.single()` when no row matches.
const NO_ROW_RESULT: QueryResult = {
  data: null,
  error: { code: "PGRST116", message: "JSON object requested, multiple (or no) rows returned" },
};

function formValues(overrides: Record<string, unknown> = {}) {
  return {
    date: new Date("2026-05-01T00:00:00+09:00"),
    amount: 1000,
    type: "expense" as const,
    accounting_group_id: tx.accounting_group_id,
    financial_account_id: FINANCIAL_ACCOUNT_ID,
    description: tx.description,
    remarks: null,
    created_by: tx.created_by,
    approved_by: tx.approved_by,
    approval_status: tx.approval_status as "pending",
    ...overrides,
  };
}

beforeEach(() => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  vi.spyOn(console, "warn").mockImplementation(() => {});
  actor = "admin";
  transactionUpdateError = null;
  transactionUpdateErrorCode = undefined;
  tx = {
    accounting_group_id: G1,
    created_by: OTHER_USER_ID,
    approval_status: "pending",
    approved_by: null,
    approved_at: null,
    rejected_reason: null,
    amount: -1000,
    receipt_url: null,
    description: "Original",
    fiscal_year_id: CURRENT_FY,
    financial_account_id: FINANCIAL_ACCOUNT_ID,
  };
  writtenRows = [{ id: TX_ID }];
  userDb = createSupabaseMock(resolveQuery);
  adminDb = createSupabaseMock(resolveQuery);
});

// ---------------------------------------------------------------------------
// updateTransactionStatus (approval flow)
// ---------------------------------------------------------------------------

describe("updateTransactionStatus", () => {
  // Bug (item 5): the UI shows approval buttons to 会計, the server rejected them.
  it("lets 会計 approve another member's pending transaction", async () => {
    actor = "accounting";

    const result = await updateTransactionStatus(TX_ID, "approved");

    expect(result).toEqual({ success: true });
    const [update] = txWrites("update");
    expect(update.payload).toMatchObject({
      approval_status: "approved",
      approved_by: ACTOR_ID,
    });
  });

  // Bug (item 5, D1): leaders passed the server check and got a false success
  // (RLS filters the UPDATE to 0 rows).
  it("rejects a group leader without writing anything", async () => {
    actor = "leader";
    writtenRows = [];

    const result = await updateTransactionStatus(TX_ID, "approved");

    expect(result).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  // Bug (item 5/6): an UPDATE that touched 0 rows was reported as success.
  it("returns an error when no row was updated", async () => {
    writtenRows = [];

    const result = await updateTransactionStatus(TX_ID, "approved");

    expect(result).toHaveProperty("error");
    expect(result).not.toHaveProperty("success");
  });

  it("rejects self-approval by an admin", async () => {
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransactionStatus(TX_ID, "approved");

    expect(result).toEqual({ error: "自分の申請を承認することはできません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("rejects self-approval by 会計", async () => {
    actor = "accounting";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransactionStatus(TX_ID, "approved");

    expect(result).toEqual({ error: "自分の申請を承認することはできません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("limits past fiscal years to admins (D7)", async () => {
    tx = { ...tx, fiscal_year_id: PAST_FY };
    actor = "accounting";

    const denied = await updateTransactionStatus(TX_ID, "approved");
    expect(denied).toEqual({ error: "過年度の申請は管理者のみ承認できます" });
    expect(txWrites("update")).toHaveLength(0);

    actor = "admin";
    const allowed = await updateTransactionStatus(TX_ID, "approved");
    expect(allowed).toEqual({ success: true });
  });

  it("writes only a still-pending row and clears the rejection reason", async () => {
    const result = await updateTransactionStatus(TX_ID, "approved", "ignored");

    expect(result).toEqual({ success: true });
    const [update] = txWrites("update");
    expect(eqValue(update, "approval_status")).toBe("pending");
    expect(eqValue(update, "created_by")).toBe(OTHER_USER_ID);
    expect(hasFilter(update, "is", "deleted_at")).toBe(true);
    expect(update.payload).toMatchObject({ rejected_reason: null });
  });

  it("stores the reason of a rejection", async () => {
    const result = await updateTransactionStatus(TX_ID, "rejected", "領収書なし");

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({
      approval_status: "rejected",
      rejected_reason: "領収書なし",
    });
  });

  it("saves an approved wallet correction in the same update as status", async () => {
    const result = await updateTransactionStatus(TX_ID, "approved", undefined, BANK_ACCOUNT_ID);

    expect(result).toEqual({ success: true });
    expect(txWrites("update")).toHaveLength(1);
    expect(txWrites("update")[0].payload).toMatchObject({
      approval_status: "approved",
      financial_account_id: BANK_ACCOUNT_ID,
    });
    expect(eqValue(txWrites("update")[0], "financial_account_id")).toBe(FINANCIAL_ACCOUNT_ID);
  });

  it("legacy approval retains the active stored wallet", async () => {
    expect(await updateTransactionStatus(TX_ID, "approved")).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({
      approval_status: "approved",
      financial_account_id: FINANCIAL_ACCOUNT_ID,
    });
  });

  it("tells the approver to use the purchase screen when the DB guard refuses a write to a just-linked expense (#215)", async () => {
    transactionUpdateError = "subsidy_purchase_rpc_required";
    transactionUpdateErrorCode = "42501";
    expect(await updateTransactionStatus(TX_ID, "approved")).toEqual({
      error: "画面を再読み込みして購入操作から実行してください",
    });
  });

  it("keeps the generic message for any other update failure", async () => {
    transactionUpdateError = "something else";
    transactionUpdateErrorCode = "42501";
    expect(await updateTransactionStatus(TX_ID, "approved")).toEqual({ error: "ステータス更新に失敗しました" });
  });

  it("requires replacing an inactive wallet before approval", async () => {
    tx = { ...tx, financial_account_id: INACTIVE_ACCOUNT_ID };
    expect(await updateTransactionStatus(TX_ID, "approved")).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  it("rejects wallet changes bundled with a rejection", async () => {
    expect(await updateTransactionStatus(TX_ID, "rejected", "領収書なし", BANK_ACCOUNT_ID))
      .toEqual({ error: "却下時に財布は変更できません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("leaves a pending transaction unchanged when the selected wallet is inactive", async () => {
    expect(await updateTransactionStatus(TX_ID, "approved", undefined, INACTIVE_ACCOUNT_ID))
      .toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  // Bug (item 5): the current status was not required to be pending.
  it("does not decide a transaction that is no longer pending", async () => {
    tx = { ...tx, approval_status: "approved", approved_by: OTHER_USER_ID };

    const result = await updateTransactionStatus(TX_ID, "rejected", "領収書なし");

    expect(result).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  it("stores the trimmed reason of a rejection", async () => {
    const result = await updateTransactionStatus(TX_ID, "rejected", "  領収書なし \n");

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ rejected_reason: "領収書なし" });
  });

  it("accepts a rejection reason of exactly the maximum length", async () => {
    const reason = "あ".repeat(REJECTED_REASON_MAX_LENGTH);

    expect(await updateTransactionStatus(TX_ID, "rejected", reason)).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ rejected_reason: reason });
  });

  it.each([undefined, "", "   \n\t "])("rejects a rejection with the reason %j without writing", async (reason) => {
    const result = await updateTransactionStatus(TX_ID, "rejected", reason);

    expect(result).toEqual({ error: REJECTED_REASON_REQUIRED_ERROR });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("rejects a rejection reason over the maximum length without writing", async () => {
    const result = await updateTransactionStatus(
      TX_ID,
      "rejected",
      "あ".repeat(REJECTED_REASON_MAX_LENGTH + 1),
    );

    expect(result).toEqual({ error: REJECTED_REASON_TOO_LONG_ERROR });
    expect(txWrites("update")).toHaveLength(0);
  });
});

// ---------------------------------------------------------------------------
// updateTransaction (edit form)
// ---------------------------------------------------------------------------

describe("updateTransaction", () => {
  // Bug (item 6, D6): leaders were allowed to edit other members' rows, which
  // RLS silently filtered to 0 rows.
  it("rejects a leader editing another member's transaction", async () => {
    actor = "leader";
    writtenRows = [];

    const result = await updateTransaction(TX_ID, formValues({ description: "x" }));

    expect(result).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  // Bug (item 5, D3): 会計 could approve their own transaction via the edit form.
  it("rejects 会計 changing the approval status of their own row", async () => {
    actor = "accounting";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({ approval_status: "approved" }),
    );

    expect(result).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  it("does not let the edit form approve an unchanged inactive wallet", async () => {
    actor = "accounting";
    tx = { ...tx, financial_account_id: INACTIVE_ACCOUNT_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({
        approval_status: "approved",
        financial_account_id: INACTIVE_ACCOUNT_ID,
      }),
    );

    expect(result).toEqual({ error: "有効な財布を選択してから承認してください" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("rejects combining an edit-form rejection with a wallet change", async () => {
    actor = "accounting";

    const result = await updateTransaction(
      TX_ID,
      formValues({
        approval_status: "rejected",
        rejected_reason: "領収書なし",
        financial_account_id: BANK_ACCOUNT_ID,
      }),
    );

    expect(result).toEqual({ error: "却下時に財布は変更できません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("lets 会計 save a content edit of their own row with the unchanged status", async () => {
    actor = "accounting";
    tx = { ...tx, created_by: ACTOR_ID, approval_status: "approved", approved_by: OTHER_USER_ID };

    const result = await updateTransaction(TX_ID, formValues({ description: "Edited" }));

    expect(result).toEqual({ success: true });
    const [update] = txWrites("update");
    expect(update.payload).toMatchObject({ description: "Edited" });
    expect(update.payload).not.toHaveProperty("approval_status");
    expect(update.payload).not.toHaveProperty("approved_by");
  });

  it("makes 会計 the approver when they approve another member's row", async () => {
    actor = "accounting";

    const result = await updateTransaction(
      TX_ID,
      formValues({ approval_status: "approved" }),
    );

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({
      approval_status: "approved",
      approved_by: ACTOR_ID,
      rejected_reason: null,
    });
  });

  it("rejects 会計 changing the status of a past fiscal year's row", async () => {
    actor = "accounting";
    tx = { ...tx, fiscal_year_id: PAST_FY };

    const result = await updateTransaction(
      TX_ID,
      formValues({ approval_status: "approved", date: PAST_FY_DATE }),
    );

    expect(result).toEqual({ error: "過年度の承認ステータスは管理者のみ変更できます" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("lets an admin correct the status of their own row", async () => {
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({ approval_status: "approved" }),
    );

    expect(result).toEqual({ success: true });
    expect(txWrites("update")).toHaveLength(1);
  });

  it("propagates a database error during an admin self-row correction", async () => {
    tx = { ...tx, created_by: ACTOR_ID };
    transactionUpdateError = "audit trigger rejected the write";

    const result = await updateTransaction(
      TX_ID,
      formValues({ approval_status: "approved" }),
    );

    expect(result).toEqual({ error: "更新に失敗しました。しばらくしてから再試行してください。" });
    expect(txWrites("update")).toHaveLength(1);
  });

  it("shows the Japanese receipt message when the DB refuses an unverified receipt on update", async () => {
    transactionUpdateError = "receipt_upload_unverified";
    transactionUpdateErrorCode = "23514";

    const result = await updateTransaction(TX_ID, formValues());

    expect(result).toEqual({ error: "書類のアップロードが完了していません。もう一度アップロードしてください" });
  });

  it("keeps the fixed legacy accounting ID as submitted when system_config differs", async () => {
    const dbAccountingId = "99999999-9999-4999-8999-999999999999";
    const legacyFixedId = "00000000-0000-4000-8000-000000000000";
    vi.mocked(getAccountingUserId).mockResolvedValueOnce(dbAccountingId);

    const result = await updateTransaction(
      TX_ID,
      formValues({ created_by: legacyFixedId, approval_status: "pending" }),
    );

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ created_by: legacyFixedId });
  });

  it("lets an admin edit another member's row", async () => {
    const result = await updateTransaction(
      TX_ID,
      formValues({ approval_status: "rejected", rejected_reason: "領収書なし" }),
    );

    expect(result).toEqual({ success: true });
  });

  describe("rejection reason in the edit form", () => {
    it("stores the trimmed reason when the status becomes rejected", async () => {
      const result = await updateTransaction(
        TX_ID,
        formValues({ approval_status: "rejected", rejected_reason: "  重複申請 " }),
      );

      expect(result).toEqual({ success: true });
      expect(txWrites("update")[0].payload).toMatchObject({
        approval_status: "rejected",
        rejected_reason: "重複申請",
      });
    });

    it.each([undefined, null, "", "   "])(
      "refuses to reject with the reason %j and writes nothing",
      async (reason) => {
        const result = await updateTransaction(
          TX_ID,
          formValues({ approval_status: "rejected", rejected_reason: reason }),
        );

        expect(result).toEqual({ error: REJECTED_REASON_REQUIRED_ERROR });
        expect(txWrites("update")).toHaveLength(0);
      },
    );

    it("refuses a reason over the maximum length and writes nothing", async () => {
      const result = await updateTransaction(
        TX_ID,
        formValues({
          approval_status: "rejected",
          rejected_reason: "あ".repeat(REJECTED_REASON_MAX_LENGTH + 1),
        }),
      );

      expect(result).toEqual({ error: REJECTED_REASON_TOO_LONG_ERROR });
      expect(txWrites("update")).toHaveLength(0);
    });

    it("clears the reason when the status moves away from rejected", async () => {
      tx = {
        ...tx,
        approval_status: "rejected",
        approved_by: OTHER_USER_ID,
        rejected_reason: "領収書なし",
      };

      const result = await updateTransaction(
        TX_ID,
        formValues({
          approval_status: "pending",
          approved_by: OTHER_USER_ID,
          rejected_reason: "領収書なし",
        }),
      );

      expect(result).toEqual({ success: true });
      expect(txWrites("update")[0].payload).toMatchObject({
        approval_status: "pending",
        rejected_reason: null,
      });
    });

    it("updates only the reason of an already rejected row", async () => {
      tx = {
        ...tx,
        approval_status: "rejected",
        approved_by: OTHER_USER_ID,
        rejected_reason: "古い理由",
      };

      const result = await updateTransaction(
        TX_ID,
        formValues({
          approval_status: "rejected",
          approved_by: OTHER_USER_ID,
          rejected_reason: "新しい理由",
        }),
      );

      expect(result).toEqual({ success: true });
      const [update] = txWrites("update");
      expect(update.payload).toMatchObject({ rejected_reason: "新しい理由" });
      expect(update.payload).not.toHaveProperty("approval_status");
      expect(update.payload).not.toHaveProperty("approved_at");
    });

    describe("rejected rows without a stored reason", () => {
      const legacyRejected = () => {
        tx = {
          ...tx,
          approval_status: "rejected",
          approved_by: OTHER_USER_ID,
          rejected_reason: null,
        };
      };
      const keepRejected = (overrides: Record<string, unknown> = {}) =>
        formValues({
          approval_status: "rejected",
          approved_by: OTHER_USER_ID,
          rejected_reason: "",
          ...overrides,
        });
      const APPROVAL_COLUMNS = [
        "approval_status",
        "approved_by",
        "approved_at",
        "rejected_reason",
      ];

      it("lets an admin edit the content without a reason or approval writes", async () => {
        legacyRejected();

        const result = await updateTransaction(TX_ID, keepRejected({ description: "Fixed" }));

        expect(result).toEqual({ success: true });
        const [update] = txWrites("update");
        expect(update.payload).toMatchObject({ description: "Fixed" });
        for (const column of APPROVAL_COLUMNS) {
          expect(update.payload).not.toHaveProperty(column);
        }
      });

      it("lets 会計 edit the content of their own rejected row", async () => {
        actor = "accounting";
        legacyRejected();
        tx = { ...tx, created_by: ACTOR_ID };

        const result = await updateTransaction(
          TX_ID,
          keepRejected({ description: "Fixed", created_by: ACTOR_ID }),
        );

        expect(result).toEqual({ success: true });
        for (const column of APPROVAL_COLUMNS) {
          expect(txWrites("update")[0].payload).not.toHaveProperty(column);
        }
      });

      it("lets 会計 edit the content of a past fiscal year's rejected row", async () => {
        actor = "accounting";
        legacyRejected();
        tx = { ...tx, fiscal_year_id: PAST_FY };

        const result = await updateTransaction(
          TX_ID,
          keepRejected({ description: "Fixed", date: PAST_FY_DATE }),
        );

        expect(result).toEqual({ success: true });
        for (const column of APPROVAL_COLUMNS) {
          expect(txWrites("update")[0].payload).not.toHaveProperty(column);
        }
      });

      it("denies 会計 a reason-only change on their own rejected row", async () => {
        actor = "accounting";
        legacyRejected();
        tx = { ...tx, created_by: ACTOR_ID };

        const result = await updateTransaction(
          TX_ID,
          keepRejected({ created_by: ACTOR_ID, rejected_reason: "後付けの理由" }),
        );

        expect(result).toEqual({ error: "自分の申請の承認ステータスは変更できません" });
        expect(txWrites("update")).toHaveLength(0);
      });

      it("denies 会計 a reason-only change on a past fiscal year's rejected row", async () => {
        actor = "accounting";
        legacyRejected();
        tx = { ...tx, fiscal_year_id: PAST_FY };

        const result = await updateTransaction(
          TX_ID,
          keepRejected({ date: PAST_FY_DATE, rejected_reason: "後付けの理由" }),
        );

        expect(result).toEqual({ error: "過年度の承認ステータスは管理者のみ変更できます" });
        expect(txWrites("update")).toHaveLength(0);
      });
    });

    it.each([undefined, null, "", "  \n"])(
      "keeps the stored reason when an unchanged rejected row is saved with %j",
      async (reason) => {
        tx = {
          ...tx,
          approval_status: "rejected",
          approved_by: OTHER_USER_ID,
          rejected_reason: "領収書なし",
        };

        const result = await updateTransaction(
          TX_ID,
          formValues({
            description: "Fixed",
            approval_status: "rejected",
            approved_by: OTHER_USER_ID,
            rejected_reason: reason,
          }),
        );

        expect(result).toEqual({ success: true });
        const [update] = txWrites("update");
        expect(update.payload).toMatchObject({ description: "Fixed" });
        expect(update.payload).not.toHaveProperty("rejected_reason");
      },
    );

    it("does not rewrite the reason of a rejected row when it is unchanged", async () => {
      tx = {
        ...tx,
        approval_status: "rejected",
        approved_by: OTHER_USER_ID,
        rejected_reason: "領収書なし",
      };

      const result = await updateTransaction(
        TX_ID,
        formValues({
          approval_status: "rejected",
          approved_by: OTHER_USER_ID,
          rejected_reason: "領収書なし",
        }),
      );

      expect(result).toEqual({ success: true });
      expect(txWrites("update")[0].payload).not.toHaveProperty("rejected_reason");
    });
  });

  it("returns an error when no row was updated", async () => {
    writtenRows = [];

    const result = await updateTransaction(TX_ID, formValues({ description: "x" }));

    expect(result).toHaveProperty("error");
  });

  it("keeps a member's own non-pending transaction read-only", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID, approval_status: "approved" };

    const result = await updateTransaction(TX_ID, formValues({ description: "x" }));

    expect(result).toEqual({ error: "受付中以外のデータは編集できません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("lets a member edit their own pending transaction in their group", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({ description: "Edited", approval_status: "approved" }),
    );

    expect(result).toEqual({ success: true });
    const [update] = txWrites("update");
    expect(update.payload).not.toHaveProperty("approval_status");
    expect(eqValue(update, "approval_status")).toBe("pending");
  });

  it("preserves the accountant-selected wallet during an applicant edit", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID, financial_account_id: BANK_ACCOUNT_ID };

    const result = await updateTransaction(TX_ID, formValues({ financial_account_id: "" }));

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).not.toHaveProperty("financial_account_id");
  });

  it("rejects a crafted applicant wallet change before saving any edit", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(TX_ID, formValues({ financial_account_id: BANK_ACCOUNT_ID }));

    expect(result).toEqual({ error: "財布を変更する権限がありません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("preserves the wallet when the update wallet is omitted", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID, financial_account_id: BANK_ACCOUNT_ID };

    const { financial_account_id, ...values } = formValues();
    expect(financial_account_id).toBe(FINANCIAL_ACCOUNT_ID);
    const result = await updateTransaction(TX_ID, values);

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).not.toHaveProperty("financial_account_id");
  });

  it("allows content edits that keep an inactive saved wallet", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID, financial_account_id: INACTIVE_ACCOUNT_ID };

    expect(await updateTransaction(TX_ID, formValues({
      description: "Edited",
      financial_account_id: INACTIVE_ACCOUNT_ID,
    })))
      .toEqual({ success: true });
    expect(txWrites("update")[0].payload).not.toHaveProperty("financial_account_id");
  });

  it("limits past-year wallet correction to admins", async () => {
    actor = "accounting";
    tx = { ...tx, fiscal_year_id: PAST_FY };
    const denied = await updateTransaction(TX_ID, formValues({
      date: PAST_FY_DATE,
      financial_account_id: BANK_ACCOUNT_ID,
    }));
    expect(denied).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);

    actor = "admin";
    const allowed = await updateTransaction(TX_ID, formValues({
      date: PAST_FY_DATE,
      financial_account_id: BANK_ACCOUNT_ID,
    }));
    expect(allowed).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ financial_account_id: BANK_ACCOUNT_ID });
  });

  it("returns a stale error if the wallet changed after it was read", async () => {
    actor = "accounting";
    writtenRows = [];

    const result = await updateTransaction(TX_ID, formValues({ financial_account_id: BANK_ACCOUNT_ID }));

    expect(result).toHaveProperty("error");
    expect(hasFilter(txWrites("update")[0], "eq", "financial_account_id")).toBe(true);
  });

  // Review finding: 会計 moved a past-FY row into the current year with a
  // content edit, then approved it through updateTransactionStatus.
  it("rejects 会計 moving a past fiscal year's row into another year", async () => {
    actor = "accounting";
    tx = { ...tx, fiscal_year_id: PAST_FY };

    const result = await updateTransaction(TX_ID, formValues());

    expect(result).toEqual({ error: "過年度の取引を別の年度に移せるのは管理者のみです" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("lets 会計 edit a past fiscal year's row within the same year", async () => {
    actor = "accounting";
    tx = { ...tx, fiscal_year_id: PAST_FY };

    const result = await updateTransaction(
      TX_ID,
      formValues({ description: "Edited", date: PAST_FY_DATE }),
    );

    expect(result).toEqual({ success: true });
  });

  it("lets an admin move a past fiscal year's row", async () => {
    tx = { ...tx, fiscal_year_id: PAST_FY };

    const result = await updateTransaction(TX_ID, formValues());

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ fiscal_year_id: CURRENT_FY });
  });

  // Review finding: a concurrent approver correction must not be overwritten.
  it("only writes a row whose approval fields and fiscal year are unchanged", async () => {
    tx = { ...tx, approval_status: "approved", approved_by: OTHER_USER_ID, approved_at: "2026-06-01T00:00:00+00:00" };

    const result = await updateTransaction(
      TX_ID,
      formValues({ approved_by: ACTOR_ID }),
    );

    expect(result).toEqual({ success: true });
    const [update] = txWrites("update");
    expect(eqValue(update, "approval_status")).toBe("approved");
    expect(eqValue(update, "approved_by")).toBe(OTHER_USER_ID);
    expect(eqValue(update, "approved_at")).toBe("2026-06-01T00:00:00+00:00");
    expect(eqValue(update, "fiscal_year_id")).toBe(CURRENT_FY);
    expect(hasFilter(update, "is", "rejected_reason")).toBe(true);
    expect(update.payload).toMatchObject({ approved_by: ACTOR_ID });
  });

  // Issue #66: an uncovered date was saved with fiscal_year_id = NULL and the
  // row vanished from the ledger.
  it.each(["admin", "accounting"] as const)(
    "rejects %s moving a row to a date no fiscal year covers without writing",
    async (who) => {
      actor = who;
      failFiscalYearLookupFor(UNCOVERED_DB_DATE, NO_ROW_RESULT);

      const result = await updateTransaction(
        TX_ID,
        formValues({ date: UNCOVERED_DATE }),
      );

      expect(result).toEqual({ error: "取引日に対応する会計年度がありません" });
      expect(txWrites("update")).toHaveLength(0);
    },
  );

  it("rejects a member moving their pending row to an uncovered date", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };
    failFiscalYearLookupFor(UNCOVERED_DB_DATE, { data: null });

    const result = await updateTransaction(
      TX_ID,
      formValues({ date: UNCOVERED_DATE }),
    );

    expect(result).toEqual({ error: "取引日に対応する会計年度がありません" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("fails closed when the fiscal-year lookup errors", async () => {
    failFiscalYearLookupFor("2026-05-01", {
      data: null,
      error: { code: "XX000", message: "db down" },
    });

    const result = await updateTransaction(TX_ID, formValues());

    expect(result).toEqual({ error: "会計年度の取得に失敗しました" });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("writes the fiscal year that covers the new date", async () => {
    actor = "accounting";

    const result = await updateTransaction(TX_ID, formValues({ description: "Edited" }));

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ fiscal_year_id: CURRENT_FY });
  });

  // Bug (item 4): the destination group was never authorized.
  it("rejects a member moving their transaction to an unrelated group", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({ accounting_group_id: G3 }),
    );

    expect(result).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });
});

describe("updateTransaction destination group (item 4)", () => {
  it("keeps a legacy row editable when the group is unchanged", async () => {
    actor = "accounting";
    tx = { ...tx, accounting_group_id: "f6f6f6f6-f6f6-4f6f-8f6f-f6f6f6f6f6f6" };

    const result = await updateTransaction(TX_ID, formValues({ description: "x" }));

    expect(result).toEqual({ success: true });
    expect(userDb.calls.some((c) => c.table === "accounting_groups")).toBe(false);
  });

  it("lets a member move their pending transaction to an open group", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({ accounting_group_id: OPEN }),
    );

    expect(result).toEqual({ success: true });
    expect(txWrites("update")[0].payload).toMatchObject({ accounting_group_id: OPEN });
  });

  it("rejects moving into the club ledger without 会計 or admin rights", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await updateTransaction(
      TX_ID,
      formValues({ accounting_group_id: CLUB }),
    );

    expect(result).toEqual({
      error: "部全体取引の作成には会計担当または管理者権限が必要です",
    });
    expect(txWrites("update")).toHaveLength(0);
  });

  it("denies the move when the destination group cannot be found", async () => {
    actor = "accounting";

    const result = await updateTransaction(
      TX_ID,
      formValues({ accounting_group_id: "f6f6f6f6-f6f6-4f6f-8f6f-f6f6f6f6f6f6" }),
    );

    expect(result).toEqual({ error: "会計グループが見つかりません" });
    expect(txWrites("update")).toHaveLength(0);
  });
});

// ---------------------------------------------------------------------------
// createTransaction
// ---------------------------------------------------------------------------

describe("createTransaction", () => {
  it("rejects Tier 7 before attempting receipt cleanup or financial writes", async () => {
    actor = "tier7";

    const result = await createTransaction(formValues(), "some/path.png", TX_ID);

    expect(result).toHaveProperty("error");
    expect(txWrites("insert")).toHaveLength(0);
    expect(removeUnreferencedReceipt).not.toHaveBeenCalled();
  });


  // Bug (item 4): only the club case was checked, not group membership.
  it("rejects filing into a restricted group the user has no role in", async () => {
    actor = "outsider";

    const result = await createTransaction(
      formValues({ accounting_group_id: G1 }),
      null,
      TX_ID,
    );

    expect(result).toHaveProperty("error");
    expect(txWrites("insert")).toHaveLength(0);
  });

  it("shows the Japanese receipt message when the DB refuses the attached receipt", async () => {
    userDb = createSupabaseMock((call) =>
      call.table === "transactions" && call.op === "insert"
        ? { error: { message: "receipt_object_missing", code: "23514" } }
        : resolveQuery(call),
    );

    const result = await createTransaction(formValues(), `${ACTOR_ID}/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf`, TX_ID);

    expect(result).toEqual({ error: "添付する書類が見つかりません。もう一度アップロードしてください" });
  });

  it("lets a member file into their own group and open groups", async () => {
    actor = "member";

    for (const group of [G1, OPEN]) {
      const result = await createTransaction(
        formValues({ accounting_group_id: group }),
        null,
        TX_ID,
      );
      expect(result).toEqual({ success: true });
    }
    expect(txWrites("insert")).toHaveLength(2);
  });

  it("lets 会計 file into the club ledger but not a leader", async () => {
    actor = "accounting";
    expect(
      await createTransaction(formValues({ accounting_group_id: CLUB }), null, TX_ID),
    ).toEqual({ success: true });

    actor = "leader";
    expect(
      await createTransaction(formValues({ accounting_group_id: CLUB }), null, TX_ID),
    ).toEqual({ error: "部全体取引の作成には会計担当または管理者権限が必要です" });
  });

  it("lets accounting create a bank-wallet transaction", async () => {
    actor = "accounting";
    expect(await createTransaction(formValues({ financial_account_id: BANK_ACCOUNT_ID }), null, TX_ID))
      .toEqual({ success: true });
    expect(txWrites("insert")[0].payload).toMatchObject({ financial_account_id: BANK_ACCOUNT_ID });
  });

  it("does not let applicants choose a non-default wallet", async () => {
    actor = "member";
    expect(await createTransaction(formValues({ financial_account_id: BANK_ACCOUNT_ID }), null, TX_ID))
      .toHaveProperty("error");
    expect(txWrites("insert")).toHaveLength(0);
  });

  it("rejects a missing default cash wallet", async () => {
    userDb = createSupabaseMock((call) =>
      call.table === "financial_accounts" && hasFilter(call, "eq", "type")
        ? { data: null }
        : resolveQuery(call),
    );
    expect(await createTransaction(formValues({ financial_account_id: "" }), null, TX_ID))
      .toEqual({ error: "財布の取得に失敗しました" });
    expect(txWrites("insert")).toHaveLength(0);
  });

  it("rejects inactive and unknown wallets", async () => {
    actor = "accounting";
    expect(await createTransaction(formValues({ financial_account_id: INACTIVE_ACCOUNT_ID }), null, TX_ID))
      .toHaveProperty("error");
    expect(await createTransaction(formValues({ financial_account_id: UNKNOWN_ACCOUNT_ID }), null, TX_ID))
      .toHaveProperty("error");
    expect(await createTransaction(formValues({ financial_account_id: BANK_ACCOUNT_ID }), null, TX_ID))
      .toEqual({ success: true });
  });

  it("fails closed when wallet correction fiscal years are unavailable", async () => {
    actor = "accounting";
    userDb = createSupabaseMock((call) =>
      call.table === "fiscal_years" ? { data: null } : resolveQuery(call),
    );

    const result = await updateTransaction(TX_ID, formValues({ financial_account_id: BANK_ACCOUNT_ID }));

    expect(result).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  // Issue #66: a transaction must never be inserted without a fiscal year.
  it("rejects a date no fiscal year covers without inserting", async () => {
    actor = "member";
    failFiscalYearLookupFor(UNCOVERED_DB_DATE, NO_ROW_RESULT);

    const result = await createTransaction(
      formValues({ date: UNCOVERED_DATE }),
      null,
      TX_ID,
    );

    expect(result).toEqual({ error: "取引日に対応する会計年度がありません" });
    expect(txWrites("insert")).toHaveLength(0);
  });

  it("rejects an empty fiscal-year lookup without inserting", async () => {
    actor = "member";
    failFiscalYearLookupFor(UNCOVERED_DB_DATE, { data: null });

    const result = await createTransaction(
      formValues({ date: UNCOVERED_DATE }),
      null,
      TX_ID,
    );

    expect(result).toEqual({ error: "取引日に対応する会計年度がありません" });
    expect(txWrites("insert")).toHaveLength(0);
  });

  it("fails closed when the fiscal-year lookup errors", async () => {
    actor = "member";
    failFiscalYearLookupFor(UNCOVERED_DB_DATE, {
      data: null,
      error: { code: "XX000", message: "db down" },
    });

    const result = await createTransaction(
      formValues({ date: UNCOVERED_DATE }),
      null,
      TX_ID,
    );

    expect(result).toEqual({ error: "会計年度の取得に失敗しました" });
    expect(txWrites("insert")).toHaveLength(0);
  });

  it("denies filing when the group lookup fails", async () => {
    actor = "admin";
    userDb = createSupabaseMock((call) =>
      call.table === "accounting_groups"
        ? { error: { message: "db down" } }
        : resolveQuery(call),
    );

    const result = await createTransaction(formValues(), null, TX_ID);

    expect(result).toEqual({ error: "会計グループの取得に失敗しました" });
    expect(txWrites("insert")).toHaveLength(0);
  });
});

// ---------------------------------------------------------------------------
// deleteTransaction
// ---------------------------------------------------------------------------

describe("deleteTransaction", () => {
  it.each(["pending", "approved"])("lets non-admin 会計 delete another member's %s transaction", async (status) => {
    actor = "accounting";
    tx = { ...tx, created_by: OTHER_USER_ID, approval_status: status };
    expect(await deleteTransaction(TX_ID)).toEqual({ success: true });
    expect(txWrites("delete")).toHaveLength(1);
  });

  // Bug (item 6): a DELETE that removed 0 rows was reported as success.
  it("returns an error when no row was deleted", async () => {
    writtenRows = [];

    const result = await deleteTransaction(TX_ID);

    expect(result).toHaveProperty("error");
  });

  it("deletes an owner's pending transaction", async () => {
    actor = "member";
    tx = { ...tx, created_by: ACTOR_ID };

    const result = await deleteTransaction(TX_ID);

    expect(result).toEqual({ success: true });
    expect(txWrites("delete")).toHaveLength(1);
  });
});

// Legacy club rows may be owned by a chair: ownership never grants a write.
describe.each(["chair", "viceChair"] as const)("club writes by %s", (clubActor) => {
  beforeEach(() => {
    actor = clubActor;
    tx = { ...tx, accounting_group_id: CLUB, created_by: ACTOR_ID };
  });

  it("rejects creation", async () => {
    expect(await createTransaction(formValues(), null, TX_ID)).toHaveProperty("error");
    expect(txWrites("insert")).toHaveLength(0);
  });

  it.each([false, true])("rejects edit including status change (%s)", async (changeStatus) => {
    expect(await updateTransaction(TX_ID, formValues(
      changeStatus ? { approval_status: "approved" } : {},
    ))).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  it("rejects moving a legacy club row to another group", async () => {
    expect(await updateTransaction(TX_ID, formValues({ accounting_group_id: OPEN })))
      .toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });

  it("rejects deletion of an own pending club row", async () => {
    expect(await deleteTransaction(TX_ID)).toHaveProperty("error");
    expect(txWrites("delete")).toHaveLength(0);
  });

  it.each(["approved", "rejected"] as const)("rejects approval decision %s", async (status) => {
    tx = { ...tx, created_by: OTHER_USER_ID };
    expect(await updateTransactionStatus(TX_ID, status, "reason")).toHaveProperty("error");
    expect(txWrites("update")).toHaveLength(0);
  });
});


describe.each(["accounting", "admin"] as const)("individual transfer protection for %s", (role) => {
  it("rejects editing, deleting and changing approval without writes", async () => {
    actor = role;
    tx = { ...tx, accounting_group_id: CLUB, transaction_kind: "transfer", approval_status: "approved" };
    expect(await updateTransaction(TX_ID, formValues())).toHaveProperty("error");
    expect(await deleteTransaction(TX_ID)).toHaveProperty("error");
    // Legacy pending transfers must not expose a one-leg approval path either.
    tx = { ...tx, approval_status: "pending" };
    expect(await updateTransactionStatus(TX_ID, "approved")).toHaveProperty("error");
    expect(writesTo(userDb.calls, "transactions")).toHaveLength(0);
    expect(writesTo(adminDb.calls, "transactions")).toHaveLength(0);
  });
});
