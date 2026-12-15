"use client";

/**
 * 支援金管理画面: デスクトップテーブル（表示の切替は呼び出し側の ResponsiveList が行う）
 * 申請一覧をテーブル形式で表示し、ステータス変更・詳細展開・編集を行う。
 */

import { Fragment, type ReactNode } from "react";
import { Receipt, FileText, ChevronDown, ArrowUpDown } from "lucide-react";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Button } from "@/components/ui/button";
import { formatStoredDate } from "@/lib/date";
import { formatCurrency } from "@/lib/format";
import {
  CATEGORY_LABELS as CATEGORY_MAP,
  EXPENSE_TYPE_LABELS as EXPENSE_TYPE_MAP,
} from "@/lib/constants/subsidy";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import { getStatusOptions } from "@/lib/status-display";
import { getSubsidyStatusTargetRestriction, type LinkedStatusContext } from "@/lib/subsidy-status";
import { EmptyState } from "@/components/feedback/empty-state";
import type { SubsidyItem, SortKey, SortOrder } from "./types";

type ManageDesktopTableProps = {
  filteredItems: SubsidyItem[];
  openDetailRows: Set<string>;
  onToggleDetailRow: (id: string) => void;
  onStatusChange: (id: string, newStatus: SubsidyItem["status"]) => void;
  onEditClick: (item: SubsidyItem) => void;
  onSortToggle: (key: SortKey) => void;
  sortKey: SortKey;
  sortOrder: SortOrder;
  isReadOnly: boolean;
  getLinkedContext: (item: SubsidyItem) => LinkedStatusContext | null;
  renderLinkedDetail: (item: SubsidyItem) => ReactNode;
  /** Grant badges (入金確認待ち / 修正中) of a linked item (PR7). */
  renderItemBadges?: (item: SubsidyItem) => ReactNode;
};

/** 支援課へ提出済みでロックされた申請 (PR6)。 */
export function FilingLockBadge() {
  return <span className="inline-block rounded border border-warning/50 bg-warning px-1.5 text-[11px] text-warning-foreground">提出済（ロック）</span>;
}

export function ManageDesktopTable({
  filteredItems,
  openDetailRows,
  onToggleDetailRow,
  onStatusChange,
  onEditClick,
  onSortToggle,
  sortKey,
  sortOrder,
  isReadOnly,
  getLinkedContext,
  renderLinkedDetail,
  renderItemBadges,
}: ManageDesktopTableProps) {
  return (
    <div className="border rounded-lg overflow-x-auto bg-card">
      <table className="w-full text-sm text-left">
        <thead className="bg-muted/50 text-muted-foreground font-medium border-b">
          <tr>
            <th className="p-3">
              <Button
                variant="ghost"
                size="sm"
                className="h-auto p-0 font-medium text-muted-foreground hover:text-foreground"
                onClick={() => onSortToggle("created_at")}
              >
                申請日
                <ArrowUpDown className="ml-1 h-3.5 w-3.5" aria-hidden="true" />
                {sortKey === "created_at" && (
                  <span className="ml-0.5 text-[10px]">
                    {sortOrder === "asc" ? "↑" : "↓"}
                  </span>
                )}
              </Button>
            </th>
            <th className="p-3">申請者</th>
            <th className="p-3">項目名</th>
            <th className="p-3">状況</th>
            <th className="p-3 text-right">
              <Button
                variant="ghost"
                size="sm"
                className="h-auto p-0 font-medium text-muted-foreground hover:text-foreground ml-auto"
                onClick={() => onSortToggle("requested_amount")}
              >
                申請額
                <ArrowUpDown className="ml-1 h-3.5 w-3.5" aria-hidden="true" />
                {sortKey === "requested_amount" && (
                  <span className="ml-0.5 text-[10px]">
                    {sortOrder === "asc" ? "↑" : "↓"}
                  </span>
                )}
              </Button>
            </th>
            <th className="p-3 text-right">算定額</th>
            <th className="p-3">添付書類</th>
            <th className="p-3 w-[60px]">詳細</th>
            <th className="p-3 w-[80px]"></th>
          </tr>
        </thead>
        <tbody className="divide-y">
          {filteredItems.length === 0 ? (
            <tr>
              <td colSpan={9} className="p-6">
                <EmptyState message="該当する支援金申請はありません" className="py-0" />
              </td>
            </tr>
          ) : (
            filteredItems.map((item) => {
              const receiptViewUrl = getReceiptViewUrl(item.receipt_url);
              const evidenceViewUrl = getReceiptViewUrl(item.evidence_url);
              return (
              <Fragment key={item.id}>
              <tr
                className="hover:bg-muted/50 transition-colors"
              >
                <td className="p-3">
                  <span className="text-sm">
                    {formatStoredDate(item.created_at)}
                  </span>
                </td>

                <td className="p-3">
                  <div
                    className="text-sm max-w-[120px] truncate"
                    title={item.applicant_name}
                  >
                    {item.applicant_name}
                  </div>
                  {item.accounting_group_name &&
                    item.accounting_group_name !== "-" && (
                      <div className="text-xs text-muted-foreground mt-0.5 truncate bg-muted inline-block px-1 rounded">
                        {item.accounting_group_name}
                      </div>
                    )}
                </td>

                <td className="p-3">
                  <div className="font-medium">{item.name}</div>
                  <div className="flex flex-wrap gap-1 mt-1">
                    <span className="px-1.5 py-0 rounded text-[11px] bg-info text-info-foreground border border-info/50">
                      {CATEGORY_MAP[item.category] || item.category}
                    </span>
                    <span className="px-1.5 py-0 rounded text-[11px] bg-muted text-muted-foreground border">
                      第{item.term}期
                    </span>
                    <span className="px-1.5 py-0 rounded text-[11px] bg-muted text-muted-foreground border">
                      {EXPENSE_TYPE_MAP[item.expense_type] ||
                        item.expense_type}
                    </span>
                  </div>
                </td>

                <td className="p-3">
                  <div className="space-y-1">
                    <Select
                      value={item.status}
                      onValueChange={(val) => onStatusChange(item.id, val as SubsidyItem["status"])}
                      disabled={isReadOnly}
                    >
                      <SelectTrigger className="w-[145px] h-8 relative shrink-0">
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {getStatusOptions("subsidy").map(({ value, label }) => {
                          const restriction = getSubsidyStatusTargetRestriction(item.status, value as SubsidyItem["status"], item.ledger_mode, getLinkedContext(item));
                          return <SelectItem key={value} value={value} disabled={isReadOnly || restriction !== null}>
                            {label}{restriction === "consult" ? "（会計確認）" : restriction === "forbidden" ? "（変更不可）" : ""}
                          </SelectItem>;
                        })}
                      </SelectContent>
                    </Select>
                    {item.filing_locked && <FilingLockBadge />}
                    {renderItemBadges?.(item)}
                    {item.ledger_mode === "linked" && <p className="max-w-[150px] text-[10px] text-muted-foreground">受領済にするには、詳細の支援課入金から確認・完了します。</p>}
                    {item.ledger_mode !== "linked" && item.status === "paid" && <p className="max-w-[150px] text-[10px] text-muted-foreground">受領済からの変更は、会計処理の確認が必要です。</p>}
                    {item.ledger_mode !== "linked" && item.status !== "receipt_submitted" && item.status !== "paid" && <p className="max-w-[150px] text-[10px] text-muted-foreground">受領済にできるのは領収書提出済からのみです。</p>}
                  </div>
                </td>

                <td className="p-3 text-right">
                  <span className="font-medium">
                    {formatCurrency(item.requested_amount)}
                  </span>
                </td>

                <td className="p-3 text-right">
                  <span
                    className={
                      item.calculated_amount > 0
                        ? "font-medium text-income"
                        : "text-muted-foreground"
                    }
                  >
                    {formatCurrency(item.calculated_amount)}
                  </span>
                </td>

                <td className="p-3 text-sm">
                  <div className="flex flex-col gap-1">
                    {receiptViewUrl ? (
                      <a
                        href={receiptViewUrl}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="flex items-center text-primary hover:underline text-xs"
                      >
                        <Receipt className="h-4 w-4 mr-1" aria-hidden="true" />
                        領収書
                      </a>
                    ) : null}
                    {evidenceViewUrl ? (
                      <a
                        href={evidenceViewUrl}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="flex items-center text-primary hover:underline text-xs"
                      >
                        <FileText className="h-4 w-4 mr-1" aria-hidden="true" />
                        根拠書類
                      </a>
                    ) : null}
                    {!receiptViewUrl && !evidenceViewUrl && "-"}
                  </div>
                </td>

                <td className="p-3 align-middle">
                  <Button
                    variant="ghost"
                    size="sm"
                    className="h-8 px-2"
                    aria-label={`詳細（${item.name}）`}
                    aria-expanded={openDetailRows.has(item.id)}
                    onClick={() => onToggleDetailRow(item.id)}
                  >
                    <ChevronDown
                      className={`h-4 w-4 transition-transform ${
                        openDetailRows.has(item.id) ? "rotate-180" : ""
                      }`} aria-hidden="true" />
                  </Button>
                </td>

                <td className="p-3 align-middle text-right shrink-0">
                  {!isReadOnly && (
                    <Button
                      variant="ghost"
                      size="sm"
                      onClick={() => onEditClick(item)}
                    >
                      編集
                    </Button>
                  )}
                </td>
              </tr>
              {openDetailRows.has(item.id) && (
                <tr key={`${item.id}-detail`} className="bg-muted/30">
                  <td colSpan={9} className="px-4 py-3">
                    <div className="grid grid-cols-3 gap-x-6 gap-y-2 text-sm">
                      <div>
                        <span className="font-medium text-muted-foreground">実経費額: </span>
                        <span
                          className={
                            item.actual_expense > 0
                              ? "font-medium text-expense"
                              : "text-muted-foreground"
                          }
                        >
                          {formatCurrency(item.actual_expense)}
                        </span>
                      </div>
                      <div>
                        <span className="font-medium text-muted-foreground">受領日: </span>
                        <span>{item.receipt_date ? formatStoredDate(item.receipt_date) : "-"}</span>
                      </div>
                      <div>
                        <span className="font-medium text-muted-foreground">使用時期: </span>
                        <span>{item.usage_period || "-"}</span>
                      </div>
                      {item.justification && (
                        <div className="col-span-3">
                          <span className="font-medium text-muted-foreground">申請理由: </span>
                          <span className="whitespace-pre-wrap break-words">{item.justification}</span>
                        </div>
                      )}
                      <div className="col-span-3">
                        <span className="font-medium text-muted-foreground">備考: </span>
                        <span className="whitespace-pre-wrap break-words">{item.remarks || "-"}</span>
                      </div>
                      {item.ledger_mode === "linked" && <div className="col-span-3 border-t pt-2">{renderLinkedDetail(item)}</div>}
                    </div>
                  </td>
                </tr>
              )}
              </Fragment>
              );
            })
          )}
        </tbody>
      </table>
    </div>
  );
}
