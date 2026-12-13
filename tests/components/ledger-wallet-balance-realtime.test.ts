// @vitest-environment jsdom
import { createElement } from "react";
import { act, cleanup, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { ledgerFilterParamsSchema } from "@/lib/ledger-filters";

const CLUB = "e5e5e5e5-e5e5-4e5e-8e5e-e5e5e5e5e5e5";
const TEAM = "66666666-6666-4666-8666-666666666666";
const TEAMS = [
  { id: CLUB, name: "部全体", type: "club" },
  { id: TEAM, name: "班", type: "general" },
];
const FY = 2026;

type Handler = () => void;
type Subscription = { name: string; config: Record<string, unknown>; handler: Handler };
let subscriptions: Subscription[] = [];
const removeChannel = vi.fn();
let currentGroup = CLUB;
let shownBalances: unknown;
const balance = (amount: number) => [{ id: "w", name: "金庫", is_active: true, balance: amount }];

const fetchLedgerTransactions = vi.fn();
const fetchWalletBalances = vi.fn();

vi.mock("@/utils/supabase/client", () => ({
  createClient: () => ({
    channel: (name: string) => {
      const builder = {
        on: (_type: string, config: Record<string, unknown>, handler: Handler) => {
          subscriptions.push({ name, config, handler });
          return builder;
        },
        subscribe: () => builder,
      };
      return builder;
    },
    removeChannel,
  }),
}));
vi.mock("@/app/(authenticated)/ledger/actions", () => ({
  fetchLedgerTransactions: (...args: unknown[]) => fetchLedgerTransactions(...args),
  fetchWalletBalances: (...args: unknown[]) => fetchWalletBalances(...args),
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
  return { Card: passthrough, CardContent: passthrough, CardHeader: passthrough, CardTitle: passthrough };
});
vi.mock("@/components/fiscal-year-selector", () => ({ FiscalYearSelector: () => null }));
vi.mock("@/components/transfer-form", () => ({ TransferForm: () => null }));
vi.mock("@/components/layout/page-header", () => ({ PageHeader: () => null }));
vi.mock("@/components/feedback/error-state", () => ({ ErrorState: () => null }));
vi.mock("@/components/feedback/empty-state", () => ({ EmptyState: () => null }));
vi.mock("@/components/ledger", () => ({
  LedgerSummary: () => null,
  ClubLedgerSummary: (props: { walletBalances: unknown }) => {
    shownBalances = props.walletBalances;
    return null;
  },
  LedgerFilterBar: () => null,
  LedgerDesktopTable: () => null,
  LedgerMobileCards: () => null,
}));

const { default: LedgerView } = await import("@/components/ledger-view");
const { WALLET_BALANCE_REFETCH_DEBOUNCE_MS } = await import(
  "@/components/ledger/use-club-wallet-balances-realtime"
);

const accountingAccess = buildRoleAccess([
  { name: "会計", type: "accounting", accountingGroupId: null },
]);

function renderView(fyYear: number = FY, group: string = CLUB) {
  currentGroup = group;
  const initialData = {
    data: [], budgetAmount: 0, carryoverAmount: 0, walletBalances: balance(100),
    groupId: group, fyYear,
  };
  const view = () => createElement(LedgerView, {
    teams: TEAMS, fyYear, access: accountingAccess, financialAccounts: [], initialData,
  });
  const result = render(view());
  return {
    ...result,
    switchGroup: (next: string) => {
      currentGroup = next;
      result.rerender(view());
    },
  };
}

const balancesChannel = () => subscriptions.filter((s) => s.config.filter === undefined);
const groupChannels = () => subscriptions.filter((s) => s.config.filter !== undefined);

beforeEach(() => {
  vi.useFakeTimers();
  subscriptions = [];
  removeChannel.mockReset();
  fetchLedgerTransactions.mockReset();
  fetchWalletBalances.mockReset();
  fetchLedgerTransactions.mockResolvedValue({
    data: [], budgetAmount: 0, carryoverAmount: 0, walletBalances: balance(300),
  });
  fetchWalletBalances.mockResolvedValue({ walletBalances: balance(500) });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});
afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe("club ledger wallet balance realtime (Issue #194)", () => {
  it("subscribes to an unfiltered transactions channel for the club group", () => {
    renderView();

    expect(groupChannels()).toHaveLength(1);
    expect(groupChannels()[0].config.filter).toBe(`accounting_group_id=eq.${CLUB}`);
    expect(balancesChannel()).toHaveLength(1);
    expect(balancesChannel()[0].config).toMatchObject({
      event: "*", schema: "public", table: "transactions",
    });
  });

  it("re-fetches only the balances once for a burst of changes", async () => {
    renderView();
    const [{ handler }] = balancesChannel();

    handler();
    await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS - 1);
    handler();
    handler();
    expect(fetchWalletBalances).not.toHaveBeenCalled();

    await act(async () => {
      await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS);
    });

    expect(fetchWalletBalances).toHaveBeenCalledTimes(1);
    expect(fetchWalletBalances).toHaveBeenCalledWith({ fyYear: FY });
    expect(fetchLedgerTransactions).not.toHaveBeenCalled();
    expect(shownBalances).toEqual(balance(500));
  });

  it("keeps the current balances when the re-fetch fails", async () => {
    fetchWalletBalances.mockResolvedValue({ error: "データの取得に失敗しました" });
    renderView();

    balancesChannel()[0].handler();
    await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS);

    expect(fetchWalletBalances).toHaveBeenCalledTimes(1);
    expect(console.error).toHaveBeenCalled();
    expect(shownBalances).toEqual(balance(100));
  });

  it("opens no balance channel and never re-fetches for a team group", async () => {
    renderView(FY, TEAM);

    expect(groupChannels()).toHaveLength(1);
    expect(groupChannels()[0].config.filter).toBe(`accounting_group_id=eq.${TEAM}`);
    expect(balancesChannel()).toHaveLength(0);
    await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS * 2);
    expect(fetchWalletBalances).not.toHaveBeenCalled();
  });

  it("removes the channel and drops the pending re-fetch on unmount", async () => {
    const { unmount } = renderView();
    balancesChannel()[0].handler();

    unmount();
    await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS * 2);

    expect(removeChannel).toHaveBeenCalledTimes(2); // group channel + balance channel
    expect(fetchWalletBalances).not.toHaveBeenCalled();
  });

  it("removes the balance channel and drops the pending re-fetch when switching to a team group", async () => {
    const { switchGroup } = renderView();
    balancesChannel()[0].handler();
    const before = removeChannel.mock.calls.length;

    switchGroup(TEAM);
    await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS * 2);

    expect(removeChannel.mock.calls.length - before).toBe(2);
    expect(balancesChannel()).toHaveLength(1); // only the one opened for the club group
    expect(fetchWalletBalances).not.toHaveBeenCalled();
  });

  it("ignores a balance response that arrives after a fiscal year change", async () => {
    let resolveOld: (value: unknown) => void = () => undefined;
    fetchWalletBalances.mockImplementationOnce(
      () => new Promise((resolve) => { resolveOld = resolve; }),
    );
    const { rerender } = renderView();
    balancesChannel()[0].handler();
    await vi.advanceTimersByTimeAsync(WALLET_BALANCE_REFETCH_DEBOUNCE_MS);
    expect(fetchWalletBalances).toHaveBeenCalledWith({ fyYear: FY });

    currentGroup = CLUB;
    rerender(createElement(LedgerView, {
      teams: TEAMS, fyYear: FY - 1, access: accountingAccess, financialAccounts: [],
      initialData: null,
    }));
    await act(async () => {
      resolveOld({ walletBalances: balance(1) });
    });

    // The year change reloaded the ledger (300); the old response must not undo it.
    expect(shownBalances).toEqual(balance(300));
    expect(balancesChannel()).toHaveLength(2);
    expect(fetchWalletBalances).toHaveBeenCalledTimes(1);
  });
});
