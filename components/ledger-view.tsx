"use client";

/**
 * 出納帳のメインビュー。
 * サーバーで取得した初期データ (initialData) を使い、初回描画で二重フェッチを回避する (P-1)。
 * Realtime チャンネルは selectedGroup のみに依存し、フィルタ変更で再作成しない (P-5)。
 * 集計は lib/ledger.ts の純粋関数に委譲する (F-1)。
 */

import { useCallback, useEffect, useMemo, useState, useRef } from "react";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { fetchLedgerTransactions } from "@/app/(authenticated)/ledger/actions";
import { ROLE_TYPES } from "@/lib/roles/constants";
import {
  canCreateClubTransaction,
  canViewClubLedger,
  isAccounting,
  isAdmin,
  isClubGroup,
} from "@/lib/roles/permissions";
import type { RoleAccessContext } from "@/lib/roles/types";
import { createClient } from "@/utils/supabase/client";
import { useFilterParams } from "@/components/filters/use-filter-params";
import {
  LEDGER_FILTER_KEYS,
  effectiveLedgerFilters,
  filterLedgerRows,
  hasActiveLedgerFilter,
  ledgerFilterParamsSchema,
  ledgerSortState,
  nextLedgerSortPatch,
  resolveLedgerGroupId,
  sortLedgerRows,
  usableInitialData,
  type LedgerPageData,
  type LedgerSortKey,
} from "@/lib/ledger-filters";
import { FiscalYearSelector } from "@/components/fiscal-year-selector";
import { TransferForm } from "@/components/transfer-form";
import { buildTransferPairs } from "@/lib/transfer-pairs";
import { PageHeader } from "@/components/layout/page-header";
import { ErrorState } from "@/components/feedback/error-state";
import { TransactionStatusGuide } from "@/components/transaction/transaction-status-guide";
import { EmptyState } from "@/components/feedback/empty-state";
import {
  calculateLedgerTotals,
  calculateClubLedgerSummary,
} from "@/lib/ledger";
import type {
  LedgerTransaction,
  FinancialAccountInfo,
  WalletBalance,
} from "@/lib/ledger";

import {
  LedgerSummary,
  ClubLedgerSummary,
  LedgerFilterBar,
  LedgerDesktopTable,
  LedgerMobileCards,
} from "@/components/ledger";
import type { Team } from "@/components/ledger";
import { ResponsiveList } from "@/components/layout/responsive-list";
import { useClubWalletBalancesRealtime } from "@/components/ledger/use-club-wallet-balances-realtime";

// ---------------------------------------------------------------------------
// Props
// ---------------------------------------------------------------------------

type Props = {
  teams: Team[];
  fyYear?: number;
  /** Role context of the viewer; row permissions come from lib/roles/permissions. */
  access: RoleAccessContext;
  currentProfileId?: string;
  users?: { id: string; name: string }[];
  accountingUserId?: string;
  fiscalYears?: Array<{ year: number; is_current: boolean }>;
  selectedYear?: number;
  isReadOnly?: boolean;
  /** サーバー側で取得済みの初期データ。最初のグループ分のみ。 */
  initialData?: LedgerPageData | null;
  financialAccounts: FinancialAccountInfo[];
  walletSelectionAccounts?: Array<{ id: string; name: string; is_active: boolean | null }>;
  walletSelectionError?: boolean;
};

type LoadedScope = { groupId: string | undefined; fyYear: number | undefined };

/** 読み込み中に出す空の行。参照を固定して useMemo を無駄に走らせない。 */
const NO_ROWS: LedgerTransaction[] = [];

// ---------------------------------------------------------------------------
// コンポーネント本体
// ---------------------------------------------------------------------------

export default function LedgerView({
  teams,
  fyYear,
  access,
  currentProfileId,
  users,
  accountingUserId,
  fiscalYears,
  selectedYear,
  isReadOnly = false,
  initialData: serverData,
  financialAccounts,
  walletSelectionAccounts = [],
  walletSelectionError = false,
}: Props) {
  // --- 絞り込み・並び替え・会計グループは URL のクエリで持つ (history を書き換えるだけ) ---
  const { values: urlParams, setParams, clearParams } = useFilterParams(
    ledgerFilterParamsSchema,
  );
  // サーバーと同じ規則で決めるので、初期表示のデータ (initialData) と必ず一致する。
  // 不正・見えない・この年度にないグループは先頭のグループに戻る。
  const selectedGroup = resolveLedgerGroupId(teams, urlParams.group);

  // 初期データは、いまのグループと年度のものだけを使う (履歴の戻る操作で別のものが残ることがある)
  const [initialData] = useState(() =>
    usableInitialData(serverData, selectedGroup, fyYear),
  );

  // --- データ state ---
  // initialData がある場合は初期値として使う (P-1: 二重フェッチ回避)
  const [loading, setLoading] = useState(false);
  const [loadError, setLoadError] = useState(false);
  const [retryKey, setRetryKey] = useState(0);
  const [loadedRows, setRows] = useState<LedgerTransaction[]>(
    () => initialData?.data ?? [],
  );
  const [loadedBudgetAmount, setBudgetAmount] = useState<number>(
    () => initialData?.budgetAmount ?? 0,
  );
  const [loadedCarryoverAmount, setCarryoverAmount] = useState<number>(
    () => initialData?.carryoverAmount ?? 0,
  );
  // Club-wide wallet balances from the get_wallet_balances RPC (Issue #67).
  // null = the read failed; undefined = not loaded for this group.
  const [loadedWalletBalances, setWalletBalances] = useState<
    WalletBalance[] | null | undefined
  >(() => initialData?.walletBalances);
  // 上の行・予算・繰越がどのグループ・年度のものか。グループや年度を切り替えた直後、
  // 新しいデータが届くまで前のグループの行を見出しの下に出さないために使う。
  // 同じグループ・年度の読み直し (ledger-refresh / Realtime) では一致したままなので、行は消えない。
  const [loadedFor, setLoadedFor] = useState<LoadedScope | null>(() =>
    initialData ? { groupId: selectedGroup, fyYear } : null,
  );
  const dataIsCurrent =
    loadedFor !== null &&
    loadedFor.groupId === selectedGroup &&
    loadedFor.fyYear === fyYear;
  const rows = dataIsCurrent ? loadedRows : NO_ROWS;
  const budgetAmount = dataIsCurrent ? loadedBudgetAmount : 0;
  const carryoverAmount = dataIsCurrent ? loadedCarryoverAmount : 0;
  const walletBalances = dataIsCurrent ? loadedWalletBalances : undefined;
  // initialData を使った初回描画はスキップするためのフラグ
  const isFirstRender = useRef(!!initialData);

  const isGlobalAdmin = isAdmin(access);
  const isAccountingUser = isAccounting(access);
  const isCurrentFiscalYear =
    fiscalYears?.find((fy) => fy.year === fyYear)?.is_current ?? false;

  // 部全体会計（club-wide）はグループの type で判定する
  const selectedTeam = teams.find((t) => t.id === selectedGroup);
  // 編集ダイアログに出すグループは、開いているグループだけ
  const categoriesForSelected = useMemo(
    () => (selectedTeam ? [{ id: selectedTeam.id, name: selectedTeam.name }] : []),
    [selectedTeam],
  );
  const isClubWideGroup = selectedTeam ? isClubGroup(selectedTeam) : false;

  const ledgerReadOnly =
    isReadOnly || (isClubWideGroup && !canCreateClubTransaction(access));

  const userRoleStr = isGlobalAdmin
    ? ROLE_TYPES.ADMIN
    : isAccountingUser
      ? ROLE_TYPES.ACCOUNTING
      : ROLE_TYPES.GENERAL;

  // --- 条件の変更 ---
  const handleSort = (key: LedgerSortKey) => setParams(nextLedgerSortPatch(urlParams, key));
  const handleGroupChange = (groupId: string) => setParams({ group: groupId });

  // URL の group が使えない値 (不正・見えない・この年度にない) のときは、表示中のグループに直す
  useEffect(() => {
    if (urlParams.group !== "" && urlParams.group !== selectedGroup) {
      setParams({ group: selectedGroup });
    }
  }, [urlParams.group, selectedGroup, setParams]);

  // --- グループ / 年度変更 + Realtime + ledger-refresh を統合した effect ---
  // fetchData を effect 内のローカル関数として定義し、
  // subscription のコールバックからも呼ぶことで set-state-in-effect を回避する。
  useEffect(() => {
    let active = true;
    const supabase = createClient();

    const fetchData = async () => {
      if (!selectedGroup) return;
      setLoading(true);

      const res = await fetchLedgerTransactions({
        accountingGroupId: selectedGroup,
        fyYear,
      });

      if (!active) return;

      if ("error" in res) {
        setLoadError(true);
      } else {
        setLoadError(false);
        setRows((res.data as LedgerTransaction[]) || []);
        setBudgetAmount(Number(res.budgetAmount) || 0);
        setCarryoverAmount(Number(res.carryoverAmount) || 0);
        setWalletBalances(res.walletBalances);
        // 古い応答は下の active 判定で捨てるので、ここに来るのは今のグループ・年度のものだけ
        setLoadedFor({ groupId: selectedGroup, fyYear });
      }

      if (active) setLoading(false);
    };

    // 初回描画で initialData がある場合はフェッチをスキップ
    if (isFirstRender.current) {
      isFirstRender.current = false;
    } else {
      void fetchData();
    }

    // Realtime subscription (P-5: selectedGroup のみに依存)
    const handleRefresh = () => {
      void fetchData();
    };
    window.addEventListener("ledger-refresh", handleRefresh);

    const channel = selectedGroup
      ? supabase
          .channel(`ledger-transactions-${selectedGroup}`)
          .on(
            "postgres_changes",
            {
              event: "*",
              schema: "public",
              table: "transactions",
              filter: `accounting_group_id=eq.${selectedGroup}`,
            },
            () => {
              void fetchData();
            },
          )
          .subscribe()
      : null;

    return () => {
      active = false;
      window.removeEventListener("ledger-refresh", handleRefresh);
      if (channel) {
        void supabase.removeChannel(channel);
      }
    };
    // teams は selectedGroup の解決にだけ使う。配列の参照を依存に入れると、
    // revalidatePath のたびに (中身が同じでも) effect が走り直し、読み直しと
    // Realtime の張り直しが余計に起きる (Issue #245)。
  }, [selectedGroup, fyYear, retryKey]);

  // 部全体の財布別残高は全グループの取引の合計なので、班の取引の変更にも追従する (Issue #194)
  const handleWalletBalances = useCallback(
    (balances: WalletBalance[]) => setWalletBalances(balances),
    [],
  );
  useClubWalletBalancesRealtime({
    enabled: isClubWideGroup && canViewClubLedger(access),
    fyYear,
    onBalances: handleWalletBalances,
  });

  // --- 集計 (lib/ledger.ts の純粋関数に委譲) ---
  const totals = useMemo(
    () => calculateLedgerTotals(rows, budgetAmount, carryoverAmount),
    [rows, budgetAmount, carryoverAmount],
  );

  // --- Club-wide summary (only when club group is selected) ---
  // Wallet balances are not derived from these rows: they span every group
  // and year, so they come from the server (walletBalances state).
  const clubSummary = useMemo(() => {
    if (!isClubWideGroup) return null;
    return calculateClubLedgerSummary(rows);
  }, [rows, isClubWideGroup]);

  // 資金移動は2件で1組。フィルタで片方が隠れても組を作れるよう、全行から作る。
  const transferPairs = useMemo(() => buildTransferPairs(rows), [rows]);

  // --- フィルタ + ソート ---
  const filters = useMemo(
    () =>
      effectiveLedgerFilters(urlParams, {
        clubWide: isClubWideGroup,
        walletIds: financialAccounts.map((account) => account.id),
      }),
    [urlParams, isClubWideGroup, financialAccounts],
  );
  const sort = useMemo(() => ledgerSortState(urlParams), [urlParams]);
  const processedRows = useMemo(
    () => sortLedgerRows(filterLedgerRows(rows, filters), sort),
    [rows, filters, sort],
  );

  // --- 描画 ---
  return (
    <>
      {/* ヘッダー: グループ選択 + 年度切替 */}
      <PageHeader
        title={selectedTeam ? `${selectedTeam.name}の出納帳` : "出納帳"}
        actions={
          <div className="flex flex-wrap items-center gap-2">
            {isClubWideGroup && !ledgerReadOnly && canCreateClubTransaction(access) && (
              <TransferForm financialAccounts={financialAccounts} />
            )}
            <Select value={selectedGroup} onValueChange={handleGroupChange}>
              <SelectTrigger aria-label="会計グループ" className="w-[180px]">
                <SelectValue placeholder="グループを選択" />
              </SelectTrigger>
              <SelectContent>
                {teams.map((tm) => (
                  <SelectItem key={tm.id} value={tm.id}>
                    {tm.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {fiscalYears && fiscalYears.length > 0 && (
              <FiscalYearSelector
                fiscalYears={fiscalYears}
                selectedYear={selectedYear}
                basePath="/ledger"
              />
            )}
          </div>
        }
      />
      {isReadOnly && (
        <div className="rounded-md border border-warning/50 bg-warning px-4 py-3 text-sm text-warning-foreground">
          過年度データのため閲覧専用です
        </div>
      )}

      {loadError ? (
        <ErrorState
          title="出納帳データを読み込めませんでした"
          description="取引データの取得中にエラーが発生しました。時間をおいて再度お試しください。"
          onRetry={() => setRetryKey((current) => current + 1)}
        />
      ) : (
        <>
      {/* サマリーカード */}
      {isClubWideGroup && clubSummary ? (
        <ClubLedgerSummary
          summary={clubSummary}
          walletBalances={walletBalances}
        />
      ) : (
        <LedgerSummary
          budgetAmount={budgetAmount}
          carryoverAmount={carryoverAmount}
          totals={totals}
        />
      )}

      <TransactionStatusGuide showTransfer />

      {/* 取引一覧 */}
      <Card>
        <CardHeader>
          <CardTitle>取引一覧</CardTitle>
        </CardHeader>
        <CardContent>
          <LedgerFilterBar
            loading={loading}
            filteredCount={processedRows.length}
            totalCount={rows.length}
            filters={filters}
            onChange={setParams}
            onClear={() => clearParams(LEDGER_FILTER_KEYS)}
            hasActiveFilter={hasActiveLedgerFilter(filters)}
            financialAccounts={isClubWideGroup ? financialAccounts : undefined}
            showKindFilter={isClubWideGroup}
          />

          {processedRows.length === 0 ? (
            <EmptyState
              message={
                // 切り替え直後は前の班の行を隠しているだけなので、「ない」とは出さない
                !dataIsCurrent && !loadError
                  ? "読み込み中です…"
                  : rows.length === 0
                    ? "取引データがありません"
                    : "条件に一致する取引がありません"
              }
              className="py-6"
            />
          ) : (
            <ResponsiveList
              cards={
                <LedgerMobileCards
                  rows={processedRows}
                  currentProfileId={currentProfileId}
                  access={access}
                  isCurrentFiscalYear={isCurrentFiscalYear}
                  isReadOnly={ledgerReadOnly}
                  categoriesForSelected={categoriesForSelected}
                  userRoleStr={userRoleStr}
                  users={users}
                  accountingUserId={accountingUserId}
                  showExtendedColumns={isClubWideGroup}
                  walletSelectionAccounts={walletSelectionAccounts}
                  walletSelectionError={walletSelectionError}
                  transferPairs={transferPairs}
                />
              }
              table={
                <LedgerDesktopTable
                  rows={processedRows}
                  sort={sort}
                  onToggle={handleSort}
                  currentProfileId={currentProfileId}
                  access={access}
                  isCurrentFiscalYear={isCurrentFiscalYear}
                  isReadOnly={ledgerReadOnly}
                  categoriesForSelected={categoriesForSelected}
                  userRoleStr={userRoleStr}
                  users={users}
                  accountingUserId={accountingUserId}
                  showExtendedColumns={isClubWideGroup}
                  walletSelectionAccounts={walletSelectionAccounts}
                  walletSelectionError={walletSelectionError}
                  transferPairs={transferPairs}
                />
              }
            />
          )}
        </CardContent>
      </Card>
        </>
      )}
    </>
  );
}
