"use client";

import {
  canEditTransaction,
  canEditLinkedPurchase,
  canDeleteLinkedPurchase,
  canDeleteTransaction,
  canLinkOwnExpenseToSubsidy,
  canUnlinkSubsidyPurchase,
  canSelectTransactionWallet,
} from "@/lib/roles/permissions";
import type { ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";
import type { RoleAccessContext } from "@/lib/roles/types";

import type { TransactionSubsidyLink } from "@/lib/ledger";
import { SubsidyRowBadge } from "@/components/ledger/subsidy-row-badge";
import { useMemo, useState } from "react";
import { ExternalLink, ChevronDown } from "lucide-react";

import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Badge } from "@/components/ui/badge";
import { StatusBadge } from "@/components/status-badge";
import { RejectedReasonDisplay } from "@/components/rejected-reason-display";
import { getStatusOptions } from "@/lib/status-display";
import { EmptyState } from "@/components/feedback/empty-state";
import { Button } from "@/components/ui/button";
import { FilterBar } from "@/components/filters/filter-bar";
import { SearchFilter } from "@/components/filters/search-filter";
import { SelectFilter } from "@/components/filters/select-filter";
import { SortableHeader } from "@/components/filters/sortable-header";
import { useFilterParams } from "@/components/filters/use-filter-params";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import { TransactionRowActions } from "@/components/transaction-row-actions";
import { formatStoredDate } from "@/lib/date";
import {
  APPLICATION_FILTER_KEYS,
  applicationFilterSchema,
  applicationSortState,
  hasActiveApplicationFilter,
  nextApplicationSortPatch,
  resolveVisibleGroup,
} from "@/lib/application-filters";
import { cn } from "@/lib/utils";

const INCOME_OPTIONS = [
  { value: "expense", label: "支出" },
  { value: "income", label: "収入" },
];

type Transaction = {
  version?: number;
  approved_at?: string | null;
  approved_by?: string | null;
  subsidy_link?: TransactionSubsidyLink | null;
  /** Legacy single-item FK; such an expense cannot take purchase links. */
  subsidy_item_id?: string | null;
  isCurrentFiscalYear?: boolean;
  isReadOnly?: boolean;
  id: string;
  date: string | null;
  amount: number;
  description: string;
  approval_status: string;
  rejected_reason?: string | null;
  transaction_kind?: string | null;
  accounting_group_id?: string;
  financial_account_id: string;
  financial_account_name?: string | null;
  financial_account_is_active?: boolean | null;
  accounting_group_name: string;
  receipt_url: string | null;
  receipt_public_url: string | null;
  remarks: string | null;
  created_by: string | null;
};

export function ApplicationsTable({
  transactions,
  totalCount,
  accountingGroups = [],
  access,
  actorId,
  financialAccounts,
  defaultFinancialAccountId,
  financialAccountLoadError = false,
  subsidyPurchaseEnabled = false,
  applicantSubsidyItems = [],
  applicantSubsidyItemsLoadError = false,
}: {
  /** 条件に合う申請のうち、いま開いているページの行 */
  transactions: Transaction[];
  /** 条件に合う申請の総数 (ページをまたいだ全件) */
  totalCount: number;
  accountingGroups?: { id: string; name: string }[];
  access: RoleAccessContext;
  actorId: string;
  financialAccounts?: { id: string; name: string; type: string; is_active: boolean | null; display_order: number | null }[];
  defaultFinancialAccountId?: string;
  financialAccountLoadError?: boolean;
  /** 「支援金品目に紐付け」 is offered only while the purchase feature is on. */
  subsidyPurchaseEnabled?: boolean;
  /** The actor's own active subsidy items, for the link dialog. */
  applicantSubsidyItems?: ExpenseSubsidyItem[];
  /** The item read failed; the link dialog reports it instead of an empty list. */
  applicantSubsidyItemsLoadError?: boolean;
}) {
  const { values: urlFilters, isPending, setParams, clearParams } =
    useFilterParams(applicationFilterSchema, { mode: "router" });
  // 見えない会計グループの ID が URL にあっても、サーバーと同じく「すべて」として扱う
  const filters = useMemo(
    () => resolveVisibleGroup(urlFilters, accountingGroups.map((g) => g.id)),
    [urlFilters, accountingGroups],
  );
  const [openCards, setOpenCards] = useState<Set<string>>(new Set());
  const canSelectWallet = canSelectTransactionWallet(access);
  const sort = applicationSortState(filters);
  const hasActiveFilter = hasActiveApplicationFilter(filters);

  const groupOptions = useMemo(
    () => accountingGroups.map((g) => ({ value: g.id, label: g.name })),
    [accountingGroups],
  );
  const statusOptions = useMemo(
    () =>
      getStatusOptions("transaction").map(({ value, label }) => ({
        value,
        label,
      })),
    [],
  );

  const canLinkSubsidy = (tx: Transaction): boolean =>
    !tx.isReadOnly && canLinkOwnExpenseToSubsidy(access, tx, actorId, { enabled: subsidyPurchaseEnabled });
  const canUnlink = (tx: Transaction): boolean => !tx.isReadOnly && canUnlinkSubsidyPurchase(access, tx, actorId);
  const linkSubsidyFor = (tx: Transaction) =>
    canLinkSubsidy(tx) ? { items: applicantSubsidyItems, groups: accountingGroups, itemsLoadError: applicantSubsidyItemsLoadError } : undefined;

  const toggleSort = (key: "date" | "amount") =>
    setParams(nextApplicationSortPatch(filters, key));

  const toggleCard = (id: string) => {
    setOpenCards((prev) => {
      const next = new Set(prev);
      if (next.has(id)) {
        next.delete(id);
      } else {
        next.add(id);
      }
      return next;
    });
  };

  const formatCurrency = (amount: number) =>
    new Intl.NumberFormat("ja-JP", {
      style: "currency",
      currency: "JPY",
    }).format(amount);

  return (
    <div className="space-y-4">
      {/* フィルタ・検索バー: 条件は URL にあり、サーバーが全件から絞る */}
      <FilterBar
        resultCount={{ shown: transactions.length, total: totalCount }}
        hasActiveFilter={hasActiveFilter}
        onClear={() => clearParams(APPLICATION_FILTER_KEYS)}
      >
        <SearchFilter
          id="applications-filter-q"
          label="概要"
          placeholder="概要で検索"
          value={filters.q}
          onValueChange={(q) => setParams({ q })}
          className="sm:w-64"
        />
        <SelectFilter
          id="applications-filter-income"
          label="収支"
          value={filters.income}
          onValueChange={(income) => setParams({ income })}
          options={INCOME_OPTIONS}
          className="sm:w-32"
        />
        <SelectFilter
          id="applications-filter-group"
          label="会計区分"
          value={filters.group}
          onValueChange={(group) => setParams({ group })}
          options={groupOptions}
        />
        <SelectFilter
          id="applications-filter-status"
          label="状態"
          value={filters.status}
          onValueChange={(status) => setParams({ status })}
          options={statusOptions}
          className="sm:w-40"
        />
      </FilterBar>

      {/* テーブル / カード。条件の反映待ちの間は薄く表示する */}
      <div
        aria-busy={isPending}
        className={cn("space-y-4 transition-opacity", isPending && "opacity-60")}
      >
        {transactions.length === 0 ? (
          <EmptyState
            message={
              hasActiveFilter
                ? "条件に一致する申請がありません。"
                : "まだ申請はありません。"
            }
            className="py-6"
          />
        ) : (
          <>
            {/* PC table (xl and above) */}
            <div className="hidden xl:block">
              <div className="rounded-md border">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead className="w-[120px]">
                        <SortableHeader
                          label="日付"
                          sortKey="date"
                          current={sort}
                          onToggle={toggleSort}
                        />
                      </TableHead>
                      <TableHead>収支</TableHead>
                      <TableHead>概要</TableHead>
                      <TableHead>会計区分</TableHead>
                      <TableHead>
                        <SortableHeader
                          label="金額"
                          sortKey="amount"
                          current={sort}
                          onToggle={toggleSort}
                        />
                      </TableHead>
                      <TableHead className="w-[100px]">状態</TableHead>
                      <TableHead>備考</TableHead>
                      <TableHead className="w-[80px]">領収書</TableHead>
                      <TableHead className="w-[60px]">操作</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {transactions.map((tx) => {
                      const canEdit = !tx.isReadOnly && tx.subsidy_link?.role !== "grant" && (tx.subsidy_link?.role === "purchase" ? canEditLinkedPurchase(access, tx, actorId) : canEditTransaction(access, tx, actorId));
                      const canDelete = !tx.isReadOnly && tx.subsidy_link?.role !== "grant" && (tx.subsidy_link?.role === "purchase" ? canDeleteLinkedPurchase(access, tx, actorId) : canDeleteTransaction(access, tx, actorId));
                      return (
                        <TableRow key={tx.id}>
                          <TableCell className="font-medium">
                            {tx.date
                              ? formatStoredDate(tx.date)
                              : "-"}
                          </TableCell>
                          <TableCell>
                            {tx.amount < 0 ? (
                              <Badge
                                variant="outline"
                                className="text-expense border-expense/30"
                              >
                                支出
                              </Badge>
                            ) : (
                              <Badge
                                variant="outline"
                                className="text-income border-income/30"
                              >
                                収入
                              </Badge>
                            )}
                          </TableCell>
                          <TableCell
                            className={tx.subsidy_link ? "max-w-[260px] break-words" : "max-w-[260px] truncate"}
                            title={tx.description}
                          >
                            <SubsidyRowBadge row={tx} />{tx.description}
                          </TableCell>
                          <TableCell>
                            <Badge variant="outline" className="font-normal">
                              {tx.accounting_group_name || "-"}
                            </Badge>
                          </TableCell>
                          <TableCell
                            className={`font-semibold ${
                              tx.amount < 0 ? "text-expense" : "text-income"
                            }`}
                          >
                            {formatCurrency(Math.abs(tx.amount))}
                          </TableCell>
                          <TableCell>
                            <StatusBadge status={tx.approval_status} />
                          </TableCell>
                          <TableCell className="max-w-[200px] whitespace-pre-wrap break-words">
                            {tx.remarks || "\u2014"}
                            <RejectedReasonDisplay
                              status={tx.approval_status}
                              reason={tx.rejected_reason}
                              className="mt-1 text-sm"
                            />
                          </TableCell>
                          <TableCell>
                            {tx.receipt_public_url ? (
                              <Button variant="outline" size="sm" asChild>
                                <a
                                  href={tx.receipt_public_url}
                                  target="_blank"
                                  rel="noopener noreferrer"
                                >
                                  <ExternalLink className="h-3.5 w-3.5 mr-1" aria-hidden="true" />
                                  表示
                                </a>
                              </Button>
                            ) : (
                              "\u2014"
                            )}
                          </TableCell>
                          <TableCell>
                            {(canEdit || canDelete || canLinkSubsidy(tx) || canUnlink(tx) || (tx.subsidy_link?.role === "purchase" && tx.approval_status === "refunded")) && (
                              <TransactionRowActions
                                transaction={tx}
                                linkSubsidy={linkSubsidyFor(tx)}
                              canUnlink={canUnlink(tx)}
                                categories={accountingGroups}
                                canEdit={canEdit}
                                canDelete={canDelete}
                                financialAccounts={financialAccounts}
                                defaultFinancialAccountId={defaultFinancialAccountId}
                                canSelectFinancialAccount={canSelectWallet}
                                financialAccountLoadError={financialAccountLoadError}
                              />
                            )}
                          </TableCell>
                        </TableRow>
                      );
                    })}
                  </TableBody>
                </Table>
              </div>
            </div>

            {/* Mobile / Tablet card layout (below xl) */}
            <div className="xl:hidden space-y-3">
              {transactions.map((tx) => {
                const canEdit = !tx.isReadOnly && tx.subsidy_link?.role !== "grant" && (tx.subsidy_link?.role === "purchase" ? canEditLinkedPurchase(access, tx, actorId) : canEditTransaction(access, tx, actorId));
                const canDelete = !tx.isReadOnly && tx.subsidy_link?.role !== "grant" && (tx.subsidy_link?.role === "purchase" ? canDeleteLinkedPurchase(access, tx, actorId) : canDeleteTransaction(access, tx, actorId));
                return (
                  <Collapsible
                    key={tx.id}
                    open={openCards.has(tx.id)}
                    onOpenChange={() => toggleCard(tx.id)}
                  >
                    <div className="border rounded-lg p-4 bg-card space-y-3">
                      {/* Header row: date + amount */}
                      <div className="flex justify-between items-start gap-2">
                        <div className="min-w-0 flex-1">
                          <div className="text-xs text-muted-foreground">
                            {tx.date ? formatStoredDate(tx.date) : "-"}
                          </div>
                        </div>
                        <div className="text-right shrink-0">
                          <div
                            className={`text-base font-semibold ${
                              tx.amount < 0 ? "text-expense" : "text-income"
                            }`}
                          >
                            {formatCurrency(Math.abs(tx.amount))}
                          </div>
                        </div>
                      </div>

                      {/* Second row: description + accounting_group */}
                      <div className="flex items-center gap-2">
                        <div className={tx.subsidy_link ? "text-sm min-w-0 flex-1 break-words" : "text-sm truncate flex-1"}>
                          <SubsidyRowBadge row={tx} />{tx.description}
                        </div>
                        <Badge
                          variant="outline"
                          className="font-normal shrink-0"
                        >
                          {tx.accounting_group_name || "-"}
                        </Badge>
                      </div>

                      {/* Third row: income/expense badge + status badge */}
                      <div className="flex items-center justify-between gap-2">
                        <div className="flex items-center gap-2">
                          {tx.amount < 0 ? (
                            <Badge
                              variant="outline"
                              className="text-expense border-expense/30"
                            >
                              支出
                            </Badge>
                          ) : (
                            <Badge
                              variant="outline"
                              className="text-income border-income/30"
                            >
                              収入
                            </Badge>
                          )}
                          <StatusBadge status={tx.approval_status} />
                        </div>
                        <CollapsibleTrigger asChild>
                          <Button variant="ghost" size="sm" className="h-8 px-2">
                            詳細
                            <ChevronDown
                              className={`ml-1 h-3.5 w-3.5 transition-transform ${
                                openCards.has(tx.id) ? "rotate-180" : ""
                              }`} aria-hidden="true" />
                          </Button>
                        </CollapsibleTrigger>
                      </div>

                      {/* 却下理由は申請者がすぐ確認できるよう折りたたみの外に表示する */}
                      <RejectedReasonDisplay
                        status={tx.approval_status}
                        reason={tx.rejected_reason}
                      />

                      {/* Collapsible details */}
                      <CollapsibleContent className="space-y-3 pt-1">
                        {/* Remarks */}
                        <div className="text-sm">
                          <span className="text-muted-foreground font-medium">
                            備考:{" "}
                          </span>
                          <span className="whitespace-pre-wrap break-words">{tx.remarks || "\u2014"}</span>
                        </div>

                        {/* Receipt link */}
                        <div className="text-sm">
                          <span className="text-muted-foreground font-medium">
                            領収書:{" "}
                          </span>
                          {tx.receipt_public_url ? (
                            <Button
                              variant="outline"
                              size="sm"
                              className="h-7"
                              asChild
                            >
                              <a
                                href={tx.receipt_public_url}
                                target="_blank"
                                rel="noopener noreferrer"
                              >
                                <ExternalLink className="h-3.5 w-3.5 mr-1" aria-hidden="true" />
                                表示
                              </a>
                            </Button>
                          ) : (
                            <span>{"\u2014"}</span>
                          )}
                        </div>

                        {/* Action buttons (edit/delete) */}
                        {(canEdit || canDelete || canLinkSubsidy(tx) || canUnlink(tx) || (tx.subsidy_link?.role === "purchase" && tx.approval_status === "refunded")) && (
                          <div className="flex items-center gap-1 pt-1">
                            <TransactionRowActions
                              transaction={tx}
                              linkSubsidy={linkSubsidyFor(tx)}
                              canUnlink={canUnlink(tx)}
                              categories={accountingGroups}
                              canEdit={canEdit}
                              canDelete={canDelete}
                              financialAccounts={financialAccounts}
                              defaultFinancialAccountId={defaultFinancialAccountId}
                              canSelectFinancialAccount={canSelectWallet}
                              financialAccountLoadError={financialAccountLoadError}
                            />
                          </div>
                        )}
                      </CollapsibleContent>
                    </div>
                  </Collapsible>
                );
              })}
            </div>
          </>
        )}
      </div>
    </div>
  );
}