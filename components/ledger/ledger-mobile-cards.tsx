"use client";

/**
 * 出納帳のモバイル用カード表示。xl 未満で表示される。
 */

import { useCallback, useState } from "react";
import { formatCurrency } from "@/lib/format";
import { formatStoredDate } from "@/lib/date";
import { TransactionRowActions } from "@/components/transaction-row-actions";
import { TransferRowActions } from "./transfer-row-actions";
import { NO_TRANSFER_PAIRS, type TransferPair } from "@/lib/transfer-pairs";
import { StatusBadge } from "@/components/status-badge";
import { RejectedReasonDisplay } from "@/components/rejected-reason-display";
import { EmptyState } from "@/components/feedback/empty-state";
import { canCorrectLinkedPurchase, canDecideLinkedPurchase, canUnlinkSubsidyPurchase } from "@/lib/roles/permissions";
import { ApprovalActions } from "@/components/approval-actions";
import { SubsidyRowBadge } from "./subsidy-row-badge";
import { Button } from "@/components/ui/button";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import {
  Receipt,
  ExternalLink,
  ChevronDown,
} from "lucide-react";
import Link from "next/link";
import type { LedgerTransaction } from "./types";
import type { RoleAccessContext } from "@/lib/roles/types";
import {
  getTransactionRowPermissions,
  getTransferRowPermissions,
  isAdminOrAccounting,
  canSelectTransactionWallet,
} from "@/lib/roles/permissions";
import { TRANSACTION_KIND_LABELS } from "./types";

type Props = {
  rows: LedgerTransaction[];
  currentProfileId?: string;
  access: RoleAccessContext;
  /** Whether the displayed fiscal year is the current one (approval rule D7). */
  isCurrentFiscalYear: boolean;
  isReadOnly: boolean;
  categoriesForSelected: Array<{ id: string; name: string }>;
  userRoleStr: "admin" | "accounting" | "general";
  users?: { id: string; name: string }[];
  accountingUserId?: string;
  showExtendedColumns?: boolean;
  walletSelectionAccounts: Array<{ id: string; name: string; is_active: boolean | null }>;
  walletSelectionError: boolean;
  /** Both legs of every complete transfer, keyed by transfer_id. */
  transferPairs?: ReadonlyMap<string, TransferPair>;
};

export function LedgerMobileCards({
  rows,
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
  const [openCards, setOpenCards] = useState<Set<string>>(new Set());

  const toggleCard = useCallback((id: string) => {
    setOpenCards((prev) => {
      const next = new Set(prev);
      if (next.has(id)) {
        next.delete(id);
      } else {
        next.add(id);
      }
      return next;
    });
  }, []);

  return (
    <div className="xl:hidden space-y-3">
      {rows.length === 0 ? (
        <EmptyState message="取引データがありません" />
      ) : (
        rows.map((r) => {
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
            <Collapsible
              key={r.id}
              open={openCards.has(r.id)}
              onOpenChange={() => toggleCard(r.id)}
            >
              <div className="border rounded-lg p-4 bg-card space-y-3">
                <div className="flex justify-between items-start gap-2">
                  <div className="min-w-0 flex-1">
                    <div className="text-xs text-muted-foreground">
                      {r.date ? formatStoredDate(r.date) : "-"}
                    </div>
                    <div className="text-sm font-medium truncate">
                      {r.created_by_name || "未登録"}
                    </div>
                  </div>
                  <div className="text-right shrink-0">
                    <div
                      className={`text-base font-semibold ${
                        Number(r.amount) < 0
                          ? "text-expense"
                          : "text-income"
                      }`}
                    >
                      {formatCurrency(Number(r.amount))}
                    </div>
                  </div>
                </div>

                <div className={r.subsidy_link ? "text-sm text-muted-foreground break-words" : "text-sm text-muted-foreground truncate"}>
                  <SubsidyRowBadge row={r} className="text-xs" />
                  <span>{r.description || "-"}</span>
                </div>

                <div className="flex items-center justify-between gap-2">
                  <div className="shrink-0">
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
                  </div>
                  <CollapsibleTrigger asChild>
                    <Button variant="ghost" size="sm" className="h-8 px-2">
                      詳細
                      <ChevronDown
                        className={`ml-1 h-3.5 w-3.5 transition-transform ${
                          openCards.has(r.id) ? "rotate-180" : ""
                        }`} aria-hidden="true" />
                    </Button>
                  </CollapsibleTrigger>
                </div>

                <CollapsibleContent className="space-y-3 pt-1">
                  {showExtendedColumns && (
                    <div className="flex gap-4 text-sm">
                      {r.financial_account_name && (
                        <div>
                          <span className="text-muted-foreground font-medium">
                            財布:{" "}
                          </span>
                          <span>{r.financial_account_name}</span>
                        </div>
                      )}
                      {r.transaction_kind && (
                        <div>
                          <span className="text-muted-foreground font-medium">
                            種別:{" "}
                          </span>
                          <span>
                            {TRANSACTION_KIND_LABELS[r.transaction_kind] ||
                              r.transaction_kind}
                          </span>
                        </div>
                      )}
                    </div>
                  )}
                  {r.remarks && (
                    <div className="text-sm">
                      <span className="text-muted-foreground font-medium">
                        備考:{" "}
                      </span>
                      <span className="whitespace-pre-wrap break-words">
                        {r.remarks}
                      </span>
                    </div>
                  )}

                  <RejectedReasonDisplay
                    status={r.approval_status}
                    reason={r.rejected_reason}
                  />

                  {!r.is_subsidy && (
                    <div className="text-sm">
                      <span className="text-muted-foreground font-medium">
                        承認者:{" "}
                      </span>
                      <span>{r.approved_by_name || "—"}</span>
                    </div>
                  )}

                  <div className="flex items-center gap-1 flex-wrap">
                    {(() => {
                      if (r.is_subsidy) {
                        if (isAdminOrAccounting(access)) {
                          return (
                            <Button variant="outline" size="sm" asChild>
                              <Link href="/subsidies/manage">
                                <ExternalLink className="h-3.5 w-3.5 mr-1" aria-hidden="true" />
                                支援金
                              </Link>
                            </Button>
                          );
                        } else if (isOwner) {
                          return (
                            <Button variant="outline" size="sm" asChild>
                              <Link href="/subsidies">
                                <ExternalLink className="h-3.5 w-3.5 mr-1" aria-hidden="true" />
                                支援金
                              </Link>
                            </Button>
                          );
                        }
                        return null;
                      }
                      return null;
                    })()}
                    {r.receipt_public_url && (
                      <Button variant="outline" size="sm" asChild>
                        <a
                          href={r.receipt_public_url}
                          target="_blank"
                          rel="noopener noreferrer"
                        >
                          <Receipt className="h-3.5 w-3.5 mr-1" aria-hidden="true" />
                          領収書
                        </a>
                      </Button>
                    )}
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
                        canUnlink={!isReadOnly && canUnlinkSubsidyPurchase(access, r, currentProfileId ?? "")}
                        canChangeApprovalStatus={canChangeApprovalStatus}
                        userRole={userRoleStr}
                        users={users}
                        accountingUserId={accountingUserId}
                        financialAccounts={walletSelectionAccounts}
                        canSelectFinancialAccount={canSelectTransactionWallet(access)}
                        financialAccountLoadError={walletSelectionError}
                      />
                    )}
                  </div>
                </CollapsibleContent>
              </div>
            </Collapsible>
          );
        })
      )}
    </div>
  );
}
