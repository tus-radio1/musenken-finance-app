"use client";

/**
 * 支援金管理画面: 絞り込み欄
 * 共通の FilterBar で検索・カテゴリ・期・申請者・状況を並べる。
 * PC の並び替えは表の見出しで行う。見出しのない狭い画面だけ「並び替え」欄を出す。
 */

import { FilterBar } from "@/components/filters/filter-bar";
import { ComboboxFilter } from "@/components/filters/combobox-filter";
import { FilterField } from "@/components/filters/filter-field";
import { SearchFilter } from "@/components/filters/search-filter";
import { SelectFilter } from "@/components/filters/select-filter";
import { LIST_VIEW_CLASS } from "@/components/layout/responsive-list";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { getStatusOptions } from "@/lib/status-display";
import type { MemberOption } from "@/lib/member-options";
import {
  MANAGE_CATEGORY_OPTIONS,
  MANAGE_SORT_CHOICES,
  MANAGE_TERM_OPTIONS,
  parseManageSortChoice,
  type ManageFilterParams,
} from "@/lib/subsidy-manage-filters";

const STATUS_OPTIONS = getStatusOptions("subsidy").map(({ value, label }) => ({
  value,
  label,
}));

type ManageFilterBarProps = {
  filters: ManageFilterParams;
  onChange: (patch: Partial<ManageFilterParams>) => void;
  onClear: () => void;
  hasActiveFilter: boolean;
  resultCount: { shown: number; total: number };
  /** 申請者の候補 (会計が先頭) */
  memberOptions: MemberOption[];
};

export function ManageFilterBar({
  filters,
  onChange,
  onClear,
  hasActiveFilter,
  resultCount,
  memberOptions,
}: ManageFilterBarProps) {
  return (
    <FilterBar
      resultCount={resultCount}
      hasActiveFilter={hasActiveFilter}
      onClear={onClear}
    >
      <SearchFilter
        id="subsidy-filter-q"
        label="検索"
        placeholder="項目名で検索"
        className="sm:w-64"
        value={filters.q}
        onValueChange={(q) => onChange({ q })}
      />
      <SelectFilter
        id="subsidy-filter-category"
        label="カテゴリ"
        value={filters.category}
        options={MANAGE_CATEGORY_OPTIONS}
        onValueChange={(category) => onChange({ category })}
      />
      <SelectFilter
        id="subsidy-filter-term"
        label="期"
        value={filters.term}
        options={MANAGE_TERM_OPTIONS}
        allLabel="すべての期"
        className="sm:w-36"
        onValueChange={(term) => onChange({ term })}
      />
      <ComboboxFilter
        id="subsidy-filter-applicant"
        label="申請者"
        options={memberOptions}
        allLabel="すべての申請者"
        value={filters.applicant}
        onValueChange={(applicant) => onChange({ applicant })}
      />
      <SelectFilter
        id="subsidy-filter-status"
        label="状況"
        value={filters.status}
        options={STATUS_OPTIONS}
        allLabel="すべての状況"
        onValueChange={(status) => onChange({ status })}
      />
      <FilterField
        id="subsidy-filter-sort"
        label="並び替え"
        className={LIST_VIEW_CLASS.cards}
      >
        <Select
          value={`${filters.sort}:${filters.dir}`}
          onValueChange={(value) => {
            const choice = parseManageSortChoice(value);
            if (choice) onChange(choice);
          }}
        >
          <SelectTrigger id="subsidy-filter-sort" className="w-full">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {MANAGE_SORT_CHOICES.map((choice) => (
              <SelectItem key={choice.value} value={choice.value}>
                {choice.label}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </FilterField>
    </FilterBar>
  );
}
