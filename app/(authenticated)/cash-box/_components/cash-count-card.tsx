import type { ReactElement } from "react";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  currencyLabel,
  describeCashDifference,
  foreignItemTotalText,
  foreignTotalsByCurrency,
  jpyBreakdown,
  jpyTotal,
  type CashCountRecord,
} from "@/lib/cash-count";
import { formatCurrency } from "@/lib/format";
import { CashCountFormDialog } from "./cash-count-form-dialog";
import { DeleteCashCountButton } from "./delete-cash-count-button";

type Props = {
  record: CashCountRecord;
  /** Ledger cash-wallet balance as of `record.countedOn`; null when it could not be read. */
  ledgerBalance: number | null;
};

const DIFFERENCE_BADGE_VARIANT = {
  match: "secondary",
  over: "default",
  short: "destructive",
} as const;

export function CashCountCard({ record, ledgerBalance }: Props): ReactElement {
  const total = jpyTotal(record.yen);
  const difference = ledgerBalance === null ? null : describeCashDifference(total, ledgerBalance);
  const foreignGroups = foreignTotalsByCurrency(record.foreignItems);

  return (
    <Card data-testid="cash-count-card" aria-label={`${record.countedOn} の金庫の枚数`}>
      <CardHeader className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <CardTitle className="text-lg">{record.countedOn}</CardTitle>
        <div className="flex items-center gap-2">
          <CashCountFormDialog mode="edit" record={record} />
          <DeleteCashCountButton id={record.id} countedOn={record.countedOn} />
        </div>
      </CardHeader>
      <CardContent className="space-y-6">
        <dl className="grid gap-4 sm:grid-cols-3">
          <div>
            <dt className="text-sm text-muted-foreground">日本円の合計（数えた枚数）</dt>
            <dd className="text-xl font-semibold tabular-nums">{formatCurrency(total)}</dd>
          </div>
          <div>
            <dt className="text-sm text-muted-foreground">
              {`台帳の金庫残高（${record.countedOn} 時点）`}
            </dt>
            <dd className="text-xl font-semibold tabular-nums">
              {ledgerBalance === null ? "取得できませんでした" : formatCurrency(ledgerBalance)}
            </dd>
          </div>
          <div>
            <dt className="text-sm text-muted-foreground">差額（数えた合計 − 台帳残高）</dt>
            <dd className="text-xl font-semibold tabular-nums">
              {difference === null ? (
                "−"
              ) : (
                <Badge variant={DIFFERENCE_BADGE_VARIANT[difference.tone]} className="text-base">
                  {difference.label}
                </Badge>
              )}
            </dd>
          </div>
        </dl>

        <div className="grid gap-6 md:grid-cols-2">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>金種</TableHead>
                <TableHead className="text-right">枚数</TableHead>
                <TableHead className="text-right">小計</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {jpyBreakdown(record.yen).map((row) => (
                <TableRow key={row.key} className={row.quantity === 0 ? "text-muted-foreground" : undefined}>
                  <TableCell>{row.label}</TableCell>
                  <TableCell className="text-right tabular-nums">{row.quantity.toLocaleString("ja-JP")}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatCurrency(row.subtotal)}</TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>

          <div className="space-y-4">
            <h3 className="text-sm font-semibold">その他（外貨・日本円の合計に含みません）</h3>
            {foreignGroups.length === 0 ? (
              <p className="text-sm text-muted-foreground">外貨の記録はありません。</p>
            ) : (
              foreignGroups.map((group) => (
                <div key={group.currency} className="space-y-1" data-testid="cash-count-foreign-group">
                  <p className="flex items-baseline justify-between gap-2 text-sm font-medium">
                    <span>{`${group.currency} ${currencyLabel(group.currency)}`}</span>
                    <span className="tabular-nums">{`合計 ${group.totalText}`}</span>
                  </p>
                  <ul className="space-y-0.5 text-sm text-muted-foreground">
                    {group.items.map((item, index) => (
                      <li key={index} className="flex justify-between gap-2 tabular-nums">
                        <span>{`${item.denomination} × ${item.quantity.toLocaleString("ja-JP")}枚`}</span>
                        <span>{foreignItemTotalText(item)}</span>
                      </li>
                    ))}
                  </ul>
                </div>
              ))
            )}
          </div>
        </div>

        {record.note && (
          <div className="space-y-1">
            <h3 className="text-sm font-semibold">備考</h3>
            <p className="whitespace-pre-wrap text-sm">{record.note}</p>
          </div>
        )}
      </CardContent>
    </Card>
  );
}
