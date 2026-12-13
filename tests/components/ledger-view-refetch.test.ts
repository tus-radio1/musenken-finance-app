// @vitest-environment jsdom
import { createElement } from "react";
import { act, cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { ledgerFilterParamsSchema } from "@/lib/ledger-filters";

// Issue #245: a server re-render passes LedgerView a new `teams` array with the
// same contents (revalidatePath after an approve/reject). That must not re-run
// the data effect, which would read the whole ledger again and re-subscribe.
//
// Also: after a group / fiscal-year switch the rows of the previous group must
// not stay under the new group's heading while the new data is loading.

const TEAM_A = "66666666-6666-4666-8666-666666666666";
const TEAM_B = "77777777-7777-4777-8777-777777777777";
const FY = 2026;
const makeTeams = () => [
  { id: TEAM_A, name: "班A", type: "general" },
  { id: TEAM_B, name: "班B", type: "general" },
];

const channelNames: string[] = [];
const removeChannel = vi.fn();
let currentGroup = TEAM_A;
const fetchLedgerTransactions = vi.fn();

vi.mock("@/utils/supabase/client", () => ({
  createClient: () => ({
    channel: (name: string) => {
      channelNames.push(name);
      const builder = { on: () => builder, subscribe: () => builder };
      return builder;
    },
    removeChannel,
  }),
}));
vi.mock("@/app/(authenticated)/ledger/actions", () => ({
  fetchLedgerTransactions: (...args: unknown[]) => fetchLedgerTransactions(...args),
  fetchWalletBalances: vi.fn(),
}));
vi.mock("@/components/filters/use-filter-params", () => ({
  useFilterParams: () => ({
    values: { ...ledgerFilterParamsSchema.parse({}), group: currentGroup },
    setParams: vi.fn(),
    clearParams: vi.fn(),
  }),
}));
vi.mock("@/components/ui/select", () => {
  const passthrough = () => null;
  return {
    Select: passthrough, SelectContent: passthrough, SelectItem: passthrough,
    SelectTrigger: passthrough, SelectValue: passthrough,
  };
});
vi.mock("@/components/ui/card", () => {
  const passthrough = () => null;
  // CardContent renders its children: the rows table lives inside it.
  const content = (props: { children?: React.ReactNode }) =>
    createElement("div", null, props.children);
  return { Card: content, CardContent: content, CardHeader: passthrough, CardTitle: passthrough };
});
vi.mock("@/components/fiscal-year-selector", () => ({ FiscalYearSelector: () => null }));
vi.mock("@/components/transfer-form", () => ({ TransferForm: () => null }));
vi.mock("@/components/layout/page-header", () => ({ PageHeader: () => null }));
vi.mock("@/components/feedback/error-state", () => ({ ErrorState: () => null }));
vi.mock("@/components/feedback/empty-state", () => ({
  EmptyState: (props: { message: string }) =>
    createElement("p", { "data-testid": "empty-state" }, props.message),
}));
vi.mock("@/components/ledger", () => ({
  LedgerSummary: (props: { budgetAmount: number; totals: { income: number } }) =>
    createElement(
      "div",
      { "data-testid": "summary" },
      `budget=${props.budgetAmount};income=${props.totals.income}`,
    ),
  ClubLedgerSummary: () => null,
  LedgerFilterBar: () => null,
  LedgerDesktopTable: (props: { rows: { id: string }[] }) =>
    createElement(
      "div",
      { "data-testid": "rows" },
      props.rows.map((row) => row.id).join(","),
    ),
  LedgerMobileCards: () => null,
}));

const { default: LedgerView } = await import("@/components/ledger-view");

function row(id: string, amount: number) {
  return {
    id, amount, date: "2026-05-01", created_by: null, description: id,
    approval_status: "approved",
  };
}
const response = (rows: ReturnType<typeof row>[], budgetAmount: number) => ({
  data: rows, budgetAmount, carryoverAmount: 0, walletBalances: undefined,
});
// A fetch the test resolves by hand, to observe the state while it is in flight.
function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((res) => {
    resolve = res;
  });
  return { promise, resolve };
}
const shownRows = () => screen.queryByTestId("rows")?.textContent ?? "";
const shownSummary = () => screen.getByTestId("summary").textContent;

const accountingAccess = buildRoleAccess([
  { name: "会計", type: "accounting", accountingGroupId: null },
]);

const initialData = {
  data: [row("a1", 100)], budgetAmount: 1000, carryoverAmount: 0, walletBalances: undefined,
  groupId: TEAM_A, fyYear: FY,
};

function renderView() {
  const view = (fyYear: number = FY) =>
    createElement(LedgerView, {
      teams: makeTeams(), fyYear, access: accountingAccess,
      financialAccounts: [], initialData,
    });
  const result = render(view());
  return {
    ...result,
    // A server re-render: same contents, new array identity.
    serverRerender: (fyYear: number = FY) => result.rerender(view(fyYear)),
  };
}

beforeEach(() => {
  channelNames.length = 0;
  removeChannel.mockReset();
  fetchLedgerTransactions.mockReset();
  fetchLedgerTransactions.mockResolvedValue({
    data: [], budgetAmount: 0, carryoverAmount: 0, walletBalances: undefined,
  });
  currentGroup = TEAM_A;
});
afterEach(() => {
  cleanup();
});

describe("LedgerView data effect (Issue #245)", () => {
  it("does not fetch or subscribe again when teams is re-passed with equal contents", async () => {
    const { serverRerender } = renderView();
    expect(fetchLedgerTransactions).not.toHaveBeenCalled();
    expect(channelNames).toEqual([`ledger-transactions-${TEAM_A}`]);

    await act(async () => {
      serverRerender();
    });

    expect(fetchLedgerTransactions).not.toHaveBeenCalled();
    expect(channelNames).toHaveLength(1);
    expect(removeChannel).not.toHaveBeenCalled();
  });

  it("fetches exactly once for a ledger-refresh event followed by a server re-render", async () => {
    const { serverRerender } = renderView();

    await act(async () => {
      window.dispatchEvent(new Event("ledger-refresh"));
    });
    await act(async () => {
      serverRerender();
    });

    expect(fetchLedgerTransactions).toHaveBeenCalledTimes(1);
    expect(fetchLedgerTransactions).toHaveBeenCalledWith({
      accountingGroupId: TEAM_A, fyYear: FY,
    });
    expect(channelNames).toHaveLength(1);
    expect(removeChannel).not.toHaveBeenCalled();
  });

  it("fetches and re-subscribes when the selected group changes", async () => {
    const { serverRerender } = renderView();

    currentGroup = TEAM_B;
    await act(async () => {
      serverRerender();
    });

    expect(fetchLedgerTransactions).toHaveBeenCalledTimes(1);
    expect(fetchLedgerTransactions).toHaveBeenCalledWith({
      accountingGroupId: TEAM_B, fyYear: FY,
    });
    expect(channelNames).toEqual([
      `ledger-transactions-${TEAM_A}`,
      `ledger-transactions-${TEAM_B}`,
    ]);
    expect(removeChannel).toHaveBeenCalledTimes(1);
  });

  it("fetches and re-subscribes when the fiscal year changes", async () => {
    const { serverRerender } = renderView();

    await act(async () => {
      serverRerender(FY - 1);
    });

    expect(fetchLedgerTransactions).toHaveBeenCalledTimes(1);
    expect(fetchLedgerTransactions).toHaveBeenCalledWith({
      accountingGroupId: TEAM_A, fyYear: FY - 1,
    });
    expect(channelNames).toHaveLength(2);
    expect(removeChannel).toHaveBeenCalledTimes(1);
  });
});

describe("LedgerView while loading another group (Issue #245)", () => {
  it("keeps the server rows on the initial mount while no fetch has run", () => {
    renderView();

    expect(shownRows()).toBe("a1");
    expect(shownSummary()).toBe("budget=1000;income=100");
  });

  it("hides the previous group's rows and totals until the new group's data arrives", async () => {
    const pending = deferred<ReturnType<typeof response>>();
    fetchLedgerTransactions.mockReturnValueOnce(pending.promise);
    const { serverRerender } = renderView();

    currentGroup = TEAM_B;
    await act(async () => {
      serverRerender();
    });

    expect(shownRows()).toBe("");
    expect(shownSummary()).toBe("budget=0;income=0");
    expect(screen.getByTestId("empty-state").textContent).toBe("読み込み中です…");

    await act(async () => {
      pending.resolve(response([row("b1", 50)], 2000));
    });

    expect(shownRows()).toBe("b1");
    expect(screen.queryByTestId("empty-state")).toBeNull();
    expect(shownSummary()).toBe("budget=2000;income=50");
  });

  it("hides the previous fiscal year's rows until the new year's data arrives", async () => {
    const pending = deferred<ReturnType<typeof response>>();
    fetchLedgerTransactions.mockReturnValueOnce(pending.promise);
    const { serverRerender } = renderView();

    await act(async () => {
      serverRerender(FY - 1);
    });
    expect(shownRows()).toBe("");

    await act(async () => {
      pending.resolve(response([row("old1", 70)], 500));
    });
    expect(shownRows()).toBe("old1");
  });

  it("keeps the current rows visible while a same-group ledger-refresh refetches", async () => {
    const pending = deferred<ReturnType<typeof response>>();
    fetchLedgerTransactions.mockReturnValueOnce(pending.promise);
    renderView();

    await act(async () => {
      window.dispatchEvent(new Event("ledger-refresh"));
    });
    expect(fetchLedgerTransactions).toHaveBeenCalledTimes(1);
    expect(shownRows()).toBe("a1");
    expect(shownSummary()).toBe("budget=1000;income=100");

    await act(async () => {
      pending.resolve(response([row("a1", 100), row("a2", 30)], 1000));
    });
    expect(shownRows()).toBe("a1,a2");
  });

  it("ignores a late response for the previous group after switching groups", async () => {
    const lateForA = deferred<ReturnType<typeof response>>();
    const forB = deferred<ReturnType<typeof response>>();
    fetchLedgerTransactions
      .mockReturnValueOnce(lateForA.promise)
      .mockReturnValueOnce(forB.promise);
    const { serverRerender } = renderView();

    // A refetch for group A is still in flight when the user picks group B.
    await act(async () => {
      window.dispatchEvent(new Event("ledger-refresh"));
    });
    currentGroup = TEAM_B;
    await act(async () => {
      serverRerender();
    });

    await act(async () => {
      lateForA.resolve(response([row("a-late", 999)], 9999));
    });
    expect(shownRows()).toBe("");
    expect(shownSummary()).toBe("budget=0;income=0");

    await act(async () => {
      forB.resolve(response([row("b1", 50)], 2000));
    });
    expect(shownRows()).toBe("b1");
    expect(shownSummary()).toBe("budget=2000;income=50");
  });
});
