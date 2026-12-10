"use client";

/**
 * 出納帳のデスクトップ用テーブル表示。xl 以上で表示される。
 */

import { formatCurrency } from "@/lib/format";
import { formatStoredDate } from "@/lib/date";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { TransactionRowActions } from "@/components/transaction-row-actions";
import { TransferRowActions } from "./transfer-row-actions";
import { NO_TRANSFER_PAIRS, type TransferPair } from "@/lib/transfer-pairs";
import { StatusBadge } from "@/components/status-badge";
import { RejectedReasonDisplay } from "@/components/rejected-reason-display";
import { canCorrectLinkedPurchase, canDecideLinkedPurchase } from "@/lib/roles/permissions";
import { ApprovalActions } from "@/components/approval-actions";
import { SubsidyRowBadge } from "./subsidy-row-badge";
import { Badge } from "@/components/ui/badge";
import {
  Receipt,
  ArrowUpDown,
  ArrowUp,
  ArrowDown,
  ExternalLink,
} from "lucide-react";
import Link from "next/link";
import type { LedgerTransaction, SortKey, SortDir } from "./types";
import type { RoleAccessContext } from "@/lib/roles/types";
import {
  getTransactionRowPermissions,
  getTransferRowPermissions,
  isAdminOrAccounting,
  canSelectTransactionWallet,
} from "@/lib/roles/permissions";
import { TRANSACTION_KIND_LABELS } from "./types";

// ---------------------------------------------------------------------------
// ソート可能なヘッダーセル
// ---------------------------------------------------------------------------

function SortableHeader({
  label,
  sortKey,
  currentSortKey,
  currentSortDir,
  onSort,
  className,
}: {
  label: string;
  sortKey: SortKey;
  currentSortKey: SortKey | null;
  currentSortDir: SortDir;
  onSort: (key: SortKey) => void;
  className?: string;
}) {
  const isActive = currentSortKey === sortKey;
  return (
    <TableHead className={className}>
      <button
        type="button"
        onClick={() => onSort(sortKey)}
        className="inline-flex items-center gap-1 hover:text-foreground transition-colors cursor-pointer select-none"
      >
        {label}
        {isActive && currentSortDir === "asc" ? (
          <ArrowUp className="h-3.5 w-3.5" aria-hidden="true" />
        ) : isActive && currentSortDir === "desc" ? (
          <ArrowDown className="h-3.5 w-3.5" aria-hidden="true" />
        ) : (
          <ArrowUpDown className="h-3.5 w-3.5 opacity-30" aria-hidden="true" />
        )}
      </button>
    </TableHead>
  );
}

// ---------------------------------------------------------------------------
// デスクトップテーブル本体
// ---------------------------------------------------------------------------

type Props = {
  rows: LedgerTransaction[];
  sortKey: SortKey | null;
  sortDir: SortDir;
  onSort: (key: SortKey) => void;
  currentProfileId?: string;
  access: RoleAccessContext;
  /** Whether the displayed fiscal year is the current one (approval rule D7). */
  isCurrentFiscalYear: boolean;
  isReadOnly: boolean;
  categoriesForSelected: Array<{ id: string; name: string }>;
  userRoleStr: "admin" | "accounting" | "general";
  users?: { id: string; name: string }[];
  accountingUserId?: string;
  /** Show financial account and transaction kind columns */
  showExtendedColumns?: boolean;
  walletSelectionAccounts: Array<{ id: string; name: string; is_active: boolean | null }>;
  walletSelectionError: boolean;
  /** Both legs of every complete transfer, keyed by transfer_id. */
  transferPairs?: ReadonlyMap<string, TransferPair>;
};

export function LedgerDesktopTable({
  rows,
  sortKey,
  sortDir,
  onSort,
  currentProfileId,
  access,
  isCurrentFiscalYear,
  isReadOnly,
  categoriesForSelected,
  userRoleStr,
  users,
  accountingUserId,
  showExtendedColumns = false,
  walletSelectionAccounts,
  walletSelectionError,
  transferPairs = NO_TRANSFER_PAIRS,
}: Props) {
  return (
    <div className="hidden xl:block">
      <Table>
        <TableHeader>
          <TableRow>
            <SortableHeader
              label="日付"
              sortKey="date"
              currentSortKey={sortKey}
              currentSortDir={sortDir}
              onSort={onSort}
            />
            <SortableHeader
              label="申請者"
              sortKey="created_by_name"
              currentSortKey={sortKey}
              currentSortDir={sortDir}
              onSort={onSort}
            />
            <SortableHeader
              label="概要"
              sortKey="description"
              currentSortKey={sortKey}
              currentSortDir={sortDir}
              onSort={onSort}
            />
            {showExtendedColumns && (
              <>
                <TableHead>財布</TableHead>
                <TableHead>種別</TableHead>
              </>
            )}
            <SortableHeader
              label="金額"
              sortKey="amount"
              currentSortKey={sortKey}
              currentSortDir={sortDir}
              onSort={onSort}
              className="text-right"
            />
            <TableHead>領収書・詳細</TableHead>
            <TableHead>備考</TableHead>
            <SortableHeader
              label="承認状況"
              sortKey="approval_status"
              currentSortKey={sortKey}
              currentSortDir={sortDir}
              onSort={onSort}
            />
            <SortableHeader
              label="承認者"
              sortKey="approved_by_name"
              currentSortKey={sortKey}
              currentSortDir={sortDir}
              onSort={onSort}
            />
            <TableHead className="w-12"></TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {rows.map((r) => {
            const isOwner =
              !!currentProfileId && r.created_by === currentProfileId;
            const { canEdit, canDelete, canApprove, canChangeApprovalStatus } =
              getTransactionRowPermissions(access, r, {
                actorId: currentProfileId,
                isCurrentFiscalYear,
                isReadOnly,
              });
            const transferPair =
              r.transaction_kind === "transfer" && r.transfer_id
                ? transferPairs.get(r.transfer_id)
                : undefined;
            const transferPermissions = getTransferRowPermissions(access, {
              isCurrentFiscalYear,
              isReadOnly,
            });

            return (
              <TableRow key={r.id}>
                <TableCell>
                  {r.date
                    ? formatStoredDate(r.date)
                    : "-"}
                </TableCell>
                <TableCell className="text-gray-500 text-sm">
                  {r.created_by_name || "未登録"}
                </TableCell>
                <TableCell
                  className="min-w-[200px] max-w-[400px] break-words whitespace-normal space-x-2"
                  title={r.description ?? undefined}
                >
                  <SubsidyRowBadge row={r} />
                  {r.transaction_kind === "transfer" && (
                    <Badge
                      variant="secondary"
                      className="mr-1 bg-secondary text-secondary-foreground hover:bg-secondary border-none"
                    >
                      移動
                    </Badge>
                  )}
                  <span>{r.description || "-"}</span>
                </TableCell>
                {showExtendedColumns && (
                  <>
                    <TableCell className="text-sm text-muted-foreground">
                      {r.financial_account_name || "-"}
                    </TableCell>
                    <TableCell className="text-sm">
                      {r.transaction_kind
                        ? TRANSACTION_KIND_LABELS[r.transaction_kind] ||
                          r.transaction_kind
                        : "-"}
                    </TableCell>
                  </>
                )}
                <TableCell className="text-right">
                  <span
                    className={
                      Number(r.amount) < 0
                        ? "text-expense"
                        : "text-income"
                    }
                  >
                    {formatCurrency(Number(r.amount))}
                  </span>
                </TableCell>
                <TableCell>
                  {(() => {
                    if (r.is_subsidy) {
                      if (isAdminOrAccounting(access)) {
                        return (
                          <Link
                            href="/subsidies/manage"
                            className="flex items-center text-primary hover:underline text-xs"
                          >
                            <ExternalLink className="h-4 w-4 mr-1" aria-hidden="true" />
                            支援金詳細
                          </Link>
                        );
                      } else if (isOwner) {
                        return (
                          <Link
                            href="/subsidies"
                            className="flex items-center text-primary hover:underline text-xs"
                          >
                            <ExternalLink className="h-4 w-4 mr-1" aria-hidden="true" />
                            支援金詳細
                          </Link>
                        );
                      } else if (r.receipt_public_url) {
                        return (
                          <a
                            href={r.receipt_public_url}
                            target="_blank"
                            rel="noopener noreferrer"
                            className="flex items-center text-primary hover:underline text-xs"
                          >
                            <Receipt className="h-4 w-4 mr-1" aria-hidden="true" />
                            領収書確認
                          </a>
                        );
                      } else {
                        return (
                          <span className="text-gray-300 text-xs">-</span>
                        );
                      }
                    } else if (r.receipt_public_url) {
                      return (
                        <a
                          href={r.receipt_public_url}
                          target="_blank"
                          rel="noopener noreferrer"
                          className="flex items-center text-primary hover:underline text-xs"
                        >
                          <Receipt className="h-4 w-4 mr-1" aria-hidden="true" />
                          確認
                        </a>
                      );
                    } else {
                      return (
                        <span className="text-gray-300 text-xs">-</span>
                      );
                    }
                  })()}
                </TableCell>
                <TableCell
                  className="min-w-[150px] max-w-[300px] break-words whitespace-normal"
                  title={r.remarks || ""}
                >
                  {r.remarks || "-"}
                  <RejectedReasonDisplay
                    status={r.approval_status}
                    reason={r.rejected_reason}
                    className="mt-1 text-sm"
                  />
                </TableCell>
                <TableCell>
                  {r.is_subsidy ? (
                    <StatusBadge
                      status={r.subsidy_status || r.approval_status || "pending"}
                      domain="subsidy"
                    />
                  ) : r.transaction_kind === "transfer" ? (
                    <StatusBadge
                      status={r.approval_status || "approved"}
                      transactionKind={r.transaction_kind}
                    />
                  ) : (
                    <ApprovalActions
                      transactionId={r.id}
                        transactionVersion={r.version}
                        subsidyLink={r.subsidy_link}
                        canDecideLinked={!isReadOnly && !!currentProfileId && canDecideLinkedPurchase(access, r, currentProfileId)}
                        canCorrectLinked={!isReadOnly && canCorrectLinkedPurchase(access, r)}
                      status={r.approval_status || "pending"}
                      canApprove={canApprove}
                      isMyTransaction={isOwner}
                      amount={Number(r.amount)}
                      currentFinancialAccountId={r.financial_account_id}
                      currentFinancialAccountName={r.financial_account_name}
                      walletAccounts={walletSelectionAccounts}
                      walletLoadError={walletSelectionError}
                    />
                  )}
                </TableCell>
                <TableCell className="text-gray-500 text-sm">
                  {r.is_subsidy ? "-" : r.approved_by_name || "-"}
                </TableCell>
                <TableCell className="text-right">
                  {transferPair && (
                    <TransferRowActions
                      pair={transferPair}
                      canEdit={transferPermissions.canEdit}
                      canDelete={transferPermissions.canDelete}
                      walletAccounts={walletSelectionAccounts}
                    />
                  )}
                  {!r.is_subsidy && (
                    <TransactionRowActions
                      transaction={r}
                      categories={categoriesForSelected}
                      canEdit={canEdit}
                      canDelete={canDelete}
                      canChangeApprovalStatus={canChangeApprovalStatus}
                      userRole={userRoleStr}
                      users={users}
                      accountingUserId={accountingUserId}
                      financialAccounts={walletSelectionAccounts}
                      canSelectFinancialAccount={canSelectTransactionWallet(access)}
                      financialAccountLoadError={walletSelectionError}
                    />
                  )}
                </TableCell>
              </TableRow>
            );
          })}
        </TableBody>
      </Table>
    </div>
  );
}
