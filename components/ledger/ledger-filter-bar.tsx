"use client";

/**
 * 出納帳の絞り込み欄 (検索・状態・財布・種別・件数・条件のクリア)。
 * 共通の FilterBar で並べる。財布と種別は部全体会計のときだけ出す。
 */

import { FilterBar } from "@/components/filters/filter-bar";
import { SearchFilter } from "@/components/filters/search-filter";
import { SelectFilter } from "@/components/filters/select-filter";
import { getStatusOptions } from "@/lib/status-display";
import type { LedgerFilterParams } from "@/lib/ledger-filters";
import type { FinancialAccountInfo } from "./types";
import { TRANSACTION_KIND_LABELS } from "./types";

const STATUS_OPTIONS = getStatusOptions("transaction").map(
  ({ value, label }) => ({ value, label }),
);
const KIND_OPTIONS = Object.entries(TRANSACTION_KIND_LABELS).map(
  ([value, label]) => ({ value, label }),
);

type Props = {
  loading: boolean;
  filteredCount: number;
  totalCount: number;
  filters: LedgerFilterParams;
  onChange: (patch: Partial<LedgerFilterParams>) => void;
  onClear: () => void;
  hasActiveFilter: boolean;
  /** 部全体会計のときだけ渡す。空なら財布の欄は出さない */
  financialAccounts?: FinancialAccountInfo[];
  /** 部全体会計のとき true。種別の欄を出す */
  showKindFilter: boolean;
};

export function LedgerFilterBar({
  loading,
  filteredCount,
  totalCount,
  filters,
  onChange,
  onClear,
  hasActiveFilter,
  financialAccounts,
  showKindFilter,
}: Props) {
  const walletOptions = (financialAccounts ?? []).map((account) => ({
    value: account.id,
    label: account.name,
  }));

  return (
    <FilterBar
      className="mb-4"
      resultCount={
        loading ? undefined : { shown: filteredCount, total: totalCount }
      }
      hasActiveFilter={hasActiveFilter}
      onClear={onClear}
      actions={
        loading ? (
          <p className="text-xs text-muted-foreground" aria-live="polite">
            読み込み中...
          </p>
        ) : undefined
      }
    >
      <SearchFilter
        id="ledger-filter-q"
        label="検索"
        placeholder="概要・申請者・金額などで検索"
        className="sm:w-64"
        value={filters.q}
        onValueChange={(q) => onChange({ q })}
      />
      <SelectFilter
        id="ledger-filter-status"
        label="状態"
        value={filters.status}
        options={STATUS_OPTIONS}
        onValueChange={(status) => onChange({ status })}
      />
      {walletOptions.length > 0 && (
        <SelectFilter
          id="ledger-filter-wallet"
          label="財布"
          value={filters.wallet}
          options={walletOptions}
          allLabel="すべての財布"
          onValueChange={(wallet) => onChange({ wallet })}
        />
      )}
      {showKindFilter && (
        <SelectFilter
          id="ledger-filter-kind"
          label="種別"
          value={filters.kind}
          options={KIND_OPTIONS}
          allLabel="すべての種別"
          onValueChange={(kind) => onChange({ kind })}
        />
      )}
    </FilterBar>
  );
}
