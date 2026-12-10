"use client";

import {
  canEditTransaction,
  canEditLinkedPurchase,
  canDeleteLinkedPurchase,
  canDeleteTransaction,
  canSelectTransactionWallet,
} from "@/lib/roles/permissions";
import type { RoleAccessContext } from "@/lib/roles/types";

import type { TransactionSubsidyLink } from "@/lib/ledger";
import { SubsidyRowBadge } from "@/components/ledger/subsidy-row-badge";
import { useState, useMemo } from "react";
import {
  ArrowUpDown,
  Search,
  Filter,
  ExternalLink,
  ChevronDown,
} from "lucide-react";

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
import { Input } from "@/components/ui/input";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import { TransactionRowActions } from "@/components/transaction-row-actions";
import { formatStoredDate, getSortableDateValue } from "@/lib/date";

type Transaction = {
  version?: number;
  approved_at?: string | null;
  approved_by?: string | null;
  subsidy_link?: TransactionSubsidyLink | null;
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

type SortKey = "date" | "amount";
type SortOrder = "asc" | "desc";

export function ApplicationsTable({
  transactions,
  accountingGroups = [],
  access,
  actorId,
  financialAccounts,
  defaultFinancialAccountId,
  financialAccountLoadError = false,
}: {
  transactions: Transaction[];
  accountingGroups?: { id: string; name: string }[];
  access: RoleAccessContext;
  actorId: string;
  financialAccounts?: { id: string; name: string; type: string; is_active: boolean | null; display_order: number | null }[];
  defaultFinancialAccountId?: string;
  financialAccountLoadError?: boolean;
}) {
  const [searchQuery, setSearchQuery] = useState("");
  const [statusFilter, setStatusFilter] = useState<string>("all");
  const [incomeTypeFilter, setIncomeTypeFilter] = useState<string>("all");
  const [accountingGroupFilter, setAccountingGroupFilter] = useState<string>("all");
  const [sortKey, setSortKey] = useState<SortKey>("date");
  const [sortOrder, setSortOrder] = useState<SortOrder>("desc");
  const [openCards, setOpenCards] = useState<Set<string>>(new Set());
  const canSelectWallet = canSelectTransactionWallet(access);

  const toggleSort = (key: SortKey) => {
    if (sortKey === key) {
      setSortOrder((prev) => (prev === "asc" ? "desc" : "asc"));
    } else {
      setSortKey(key);
      setSortOrder("desc");
    }
  };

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

  const filtered = useMemo(() => {
    let result = [...transactions];

    // Text search (description only)
    if (searchQuery.trim()) {
      const q = searchQuery.trim().toLowerCase();
      result = result.filter((tx) => tx.description.toLowerCase().includes(q));
    }

    // Status filter
    if (statusFilter !== "all") {
      result = result.filter((tx) => tx.approval_status === statusFilter);
    }

    // Income/expense filter (based on amount sign)
    if (incomeTypeFilter === "expense") {
      result = result.filter((tx) => tx.amount < 0);
    } else if (incomeTypeFilter === "income") {
      result = result.filter((tx) => tx.amount >= 0);
    }

    // Accounting group filter
    if (accountingGroupFilter !== "all") {
      result = result.filter((tx) => tx.accounting_group_id === accountingGroupFilter);
    }

    // Sort
    result.sort((a, b) => {
      let cmp = 0;
      if (sortKey === "date") {
        const da = getSortableDateValue(a.date);
        const db = getSortableDateValue(b.date);
        cmp = da - db;
      } else if (sortKey === "amount") {
        cmp = Math.abs(a.amount) - Math.abs(b.amount);
      }
      return sortOrder === "asc" ? cmp : -cmp;
    });

    return result;
  }, [transactions, searchQuery, statusFilter, incomeTypeFilter, accountingGroupFilter, sortKey, sortOrder]);



  const formatCurrency = (amount: number) =>
    new Intl.NumberFormat("ja-JP", {
      style: "currency",
      currency: "JPY",
    }).format(amount);

  return (
    <div className="space-y-4">
      {/* フィルタ・検索バー */}
      <div className="flex flex-col sm:flex-row gap-3 flex-wrap">
        <div className="relative flex-1 min-w-[180px]">
          <Search className="absolute left-3 top-1/2 -translate-y-1/2 h-4 w-4 text-muted-foreground" aria-hidden="true" />
          <Input
            placeholder="概要で検索..."
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            className="pl-9"
          />
        </div>
        <div className="flex items-center gap-2 flex-wrap">
          <Filter className="h-4 w-4 text-muted-foreground" aria-hidden="true" />
          <Select value={incomeTypeFilter} onValueChange={setIncomeTypeFilter}>
            <SelectTrigger className="w-[130px]">
              <SelectValue placeholder="支出・収入" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">支出・収入</SelectItem>
              <SelectItem value="expense">支出</SelectItem>
              <SelectItem value="income">収入</SelectItem>
            </SelectContent>
          </Select>
          <Select value={accountingGroupFilter} onValueChange={setAccountingGroupFilter}>
            <SelectTrigger className="w-[160px]">
              <SelectValue placeholder="会計区分" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">すべての会計区分</SelectItem>
              {accountingGroups.map((g) => (
                <SelectItem key={g.id} value={g.id}>{g.name}</SelectItem>
              ))}
            </SelectContent>
          </Select>
          <Select value={statusFilter} onValueChange={setStatusFilter}>
            <SelectTrigger className="w-[140px]">
              <SelectValue placeholder="状態" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">すべての状態</SelectItem>
              {getStatusOptions("transaction").map(({ value, label }) => (
                <SelectItem key={value} value={value}>
                  {label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      </div>

      {/* テーブル / カード */}
      {filtered.length === 0 ? (
        <EmptyState
          message={
            transactions.length === 0
              ? "まだ申請はありません。"
              : "条件に一致する申請がありません。"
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
                      <Button
                        variant="ghost"
                        size="sm"
                        className="h-8 -ml-3 font-medium"
                        onClick={() => toggleSort("date")}
                      >
                        日付
                        <ArrowUpDown className="ml-1 h-3.5 w-3.5" aria-hidden="true" />
                      </Button>
                    </TableHead>
                    <TableHead>収支</TableHead>
                    <TableHead>概要</TableHead>
                    <TableHead>会計区分</TableHead>
                    <TableHead>
                      <Button
                        variant="ghost"
                        size="sm"
                        className="h-8 -ml-3 font-medium"
                        onClick={() => toggleSort("amount")}
                      >
                        金額
                        <ArrowUpDown className="ml-1 h-3.5 w-3.5" aria-hidden="true" />
                      </Button>
                    </TableHead>
                    <TableHead className="w-[100px]">状態</TableHead>
                    <TableHead>備考</TableHead>
                    <TableHead className="w-[80px]">領収書</TableHead>
                    <TableHead className="w-[60px]">操作</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {filtered.map((tx) => {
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
                          {(canEdit || canDelete || (tx.subsidy_link?.role === "purchase" && tx.approval_status === "refunded")) && (
                            <TransactionRowActions
                              transaction={tx}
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
            {filtered.map((tx) => {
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
                      {(canEdit || canDelete || (tx.subsidy_link?.role === "purchase" && tx.approval_status === "refunded")) && (
                        <div className="flex items-center gap-1 pt-1">
                          <TransactionRowActions
                            transaction={tx}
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

      {/* 件数表示 */}
      <p className="text-xs text-muted-foreground text-right">
        {filtered.length} / {transactions.length} 件表示
      </p>
    </div>
  );
}
