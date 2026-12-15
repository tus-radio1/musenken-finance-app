"use client";

/**
 * ホーム画面の「承認待ちの申請」。管理者・会計が全班の受付中の経費申請を
 * 一覧し、その場で承認・却下する（Issue #85）。
 *
 * 承認・却下は ApprovalActions（updateTransactionStatus）をそのまま使う。
 * 操作後に ApprovalActions が `ledger-refresh` を発火するので、それを受けて
 * router.refresh() でサーバー側の一覧を取り直す。
 */

import { useEffect, useMemo, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { ArrowDown, ArrowUp, ArrowUpDown, RefreshCw } from "lucide-react";
import { ApprovalActions } from "@/components/approval-actions";
import { StatusBadge } from "@/components/status-badge";
import { EmptyState } from "@/components/feedback/empty-state";
import { ResponsiveList } from "@/components/layout/responsive-list";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader } from "@/components/ui/card";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import {
  DEFAULT_QUEUE_SORT,
  ledgerHref,
  nextQueueSort,
  overflowLedgerHref,
  sortQueueRows,
  type QueueRow,
  type QueueSortDir,
  type QueueSortKey,
} from "@/lib/approval-queue";

type WalletAccount = { id: string; name: string; is_active: boolean | null };

type Props = {
  rows: QueueRow[];
  totalCount: number;
  loadError: boolean;
  linkError: boolean;
  walletAccounts: WalletAccount[];
  walletLoadError: boolean;
};

const SORT_LABELS: Record<QueueSortKey, string> = {
  group: "班",
  applicant: "申請者",
  amount: "金額",
  createdAt: "申請日",
};
const SORT_KEYS = Object.keys(SORT_LABELS) as QueueSortKey[];
const TITLE_ID = "approval-queue-title";

function SortableHead({
  sortKey,
  sort,
  onSort,
  className,
}: {
  sortKey: QueueSortKey;
  sort: { key: QueueSortKey; dir: QueueSortDir };
  onSort: (key: QueueSortKey) => void;
  className?: string;
}) {
  const active = sort.key === sortKey;
  const Icon = !active ? ArrowUpDown : sort.dir === "asc" ? ArrowUp : ArrowDown;
  return (
    <TableHead
      className={className}
      aria-sort={active ? (sort.dir === "asc" ? "ascending" : "descending") : "none"}
    >
      <button
        type="button"
        onClick={() => onSort(sortKey)}
        className="inline-flex cursor-pointer select-none items-center gap-1 transition-colors hover:text-foreground"
      >
        {SORT_LABELS[sortKey]}
        <Icon className={`h-3.5 w-3.5 ${active ? "" : "opacity-30"}`} aria-hidden="true" />
      </button>
    </TableHead>
  );
}

/** 班名。その班・年度の出納帳へ移動する */
function GroupLink({ row }: { row: QueueRow }) {
  return (
    <Link
      href={ledgerHref(row)}
      className="underline-offset-2 hover:text-primary hover:underline"
    >
      {row.groupName}
    </Link>
  );
}

export function ApprovalQueue({
  rows,
  totalCount,
  loadError,
  linkError,
  walletAccounts,
  walletLoadError,
}: Props) {
  const router = useRouter();
  const [sort, setSort] = useState(DEFAULT_QUEUE_SORT);

  useEffect(() => {
    const refresh = () => router.refresh();
    window.addEventListener("ledger-refresh", refresh);
    return () => window.removeEventListener("ledger-refresh", refresh);
  }, [router]);

  const sorted = useMemo(
    () => sortQueueRows(rows, sort.key, sort.dir),
    [rows, sort],
  );
  const showYear = useMemo(
    () => new Set(rows.map((row) => row.fiscalYear)).size > 1,
    [rows],
  );
  const overflow = Math.max(totalCount - rows.length, 0);
  const walletName = (id: string | null) =>
    walletAccounts.find((wallet) => wallet.id === id)?.name ?? null;

  const handleSort = (key: QueueSortKey) => setSort((current) => nextQueueSort(current, key));

  const renderAction = (row: QueueRow) => {
    if (row.mode === "inline") {
      return (
        <ApprovalActions
          transactionId={row.id}
          status="pending"
          canApprove
          isMyTransaction={false}
          amount={row.amount}
          currentFinancialAccountId={row.financialAccountId}
          currentFinancialAccountName={walletName(row.financialAccountId)}
          walletAccounts={walletAccounts}
          walletLoadError={walletLoadError}
        />
      );
    }
    return (
      <div className="flex flex-wrap items-center gap-2">
        <StatusBadge status="pending" />
        {row.mode === "ledger" && (
          <Link href={ledgerHref(row)} className="text-xs text-primary underline underline-offset-2">
            出納帳で処理
          </Link>
        )}
      </div>
    );
  };

  return (
    <section aria-labelledby={TITLE_ID}>
      <Card>
        <CardHeader>
          <div className="flex items-center justify-between gap-2">
            <h2 id={TITLE_ID} className="text-sm font-semibold">
              承認待ちの申請
              {!loadError && (
                <span className="ml-2 text-muted-foreground" data-testid="approval-queue-count">
                  {totalCount}件
                </span>
              )}
            </h2>
            <Button
              type="button"
              variant="ghost"
              size="sm"
              onClick={() => router.refresh()}
            >
              <RefreshCw className="mr-1 h-3.5 w-3.5" aria-hidden="true" />
              更新
            </Button>
          </div>
        </CardHeader>
        <CardContent className="space-y-3">
          {loadError && (
            <div role="alert" className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">
              承認待ちの申請を読み込めませんでした。「更新」を押すか、出納帳で確認してください。
            </div>
          )}
          {linkError && !loadError && (
            <div role="alert" className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">
              支援金との関連を確認できないため、ここでは承認・却下できません。出納帳で処理してください。
            </div>
          )}
          {!loadError && rows.length === 0 && (
            <EmptyState message="承認待ちの申請はありません" className="py-2 text-left text-xs" />
          )}
          {rows.length > 0 && (
            <ResponsiveList
              cards={
                <>
                  <div className="flex items-center gap-2">
                    <Select
                      value={sort.key}
                      onValueChange={(value) =>
                        setSort((current) => ({ ...current, key: value as QueueSortKey }))
                      }
                    >
                      <SelectTrigger className="w-36" aria-label="並び替え">
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {SORT_KEYS.map((key) => (
                          <SelectItem key={key} value={key}>
                            {SORT_LABELS[key]}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                    <Button
                      type="button"
                      variant="outline"
                      size="sm"
                      onClick={() =>
                        setSort((current) => ({
                          ...current,
                          dir: current.dir === "asc" ? "desc" : "asc",
                        }))
                      }
                    >
                      {sort.dir === "asc" ? "昇順" : "降順"}
                    </Button>
                  </div>
                  {sorted.map((row) => (
                    <div key={row.id} className="space-y-2 rounded-lg border p-3 text-sm">
                      <div className="flex items-start justify-between gap-3">
                        <div className="min-w-0">
                          <div className="truncate font-medium">{row.description}</div>
                          <div className="text-xs text-muted-foreground">
                            <GroupLink row={row} /> ・ {row.creatorName}
                            {showYear && ` ・ ${row.fiscalYear}年度`}
                          </div>
                          <div className="text-xs text-muted-foreground">
                            日付 {formatStoredDate(row.date)} ・ 申請日 {formatStoredDate(row.createdAt)}
                          </div>
                        </div>
                        <div className="shrink-0 font-semibold">{formatCurrency(row.amount)}</div>
                      </div>
                      {renderAction(row)}
                    </div>
                  ))}
                </>
              }
              table={
                <Table>
                  <TableHeader>
                    <TableRow>
                      <SortableHead sortKey="group" sort={sort} onSort={handleSort} />
                      <SortableHead sortKey="applicant" sort={sort} onSort={handleSort} />
                      <TableHead>日付</TableHead>
                      <TableHead>概要</TableHead>
                      <SortableHead sortKey="amount" sort={sort} onSort={handleSort} className="text-right" />
                      <SortableHead sortKey="createdAt" sort={sort} onSort={handleSort} />
                      {showYear && <TableHead>年度</TableHead>}
                      <TableHead>操作</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {sorted.map((row) => (
                      <TableRow key={row.id}>
                        <TableCell>
                          <GroupLink row={row} />
                        </TableCell>
                        <TableCell>{row.creatorName}</TableCell>
                        <TableCell>{formatStoredDate(row.date)}</TableCell>
                        <TableCell className="max-w-64 truncate">{row.description}</TableCell>
                        <TableCell className="text-right">{formatCurrency(row.amount)}</TableCell>
                        <TableCell>{formatStoredDate(row.createdAt)}</TableCell>
                        {showYear && <TableCell>{row.fiscalYear}年度</TableCell>}
                        <TableCell>{renderAction(row)}</TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              }
            />
          )}
          {overflow > 0 && (
            <p className="text-xs text-muted-foreground">
              他 {overflow} 件は
              <Link href={overflowLedgerHref(rows)} className="mx-1 text-primary underline underline-offset-2">
                出納帳
              </Link>
              で確認してください。
            </p>
          )}
        </CardContent>
      </Card>
    </section>
  );
}
