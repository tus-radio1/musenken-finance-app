"use client";

/**
 * Club-wide ledger summary cards.
 * Shows: income, expense, balance, wallet balances, and transfer total.
 *
 * Wallet balances come from the get_wallet_balances RPC (Issue #67): every
 * accounting group's approved-onward transactions through the end of the
 * selected fiscal year. Inactive wallets that still hold money are shown with
 * a "（停止中）" note; 合計残高 always covers every wallet.
 */

import { formatCurrency } from "@/lib/format";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  selectWalletBalancesForDisplay,
  type ClubLedgerSummary as ClubSummaryType,
  type WalletBalance,
} from "@/lib/ledger";

type Props = {
  summary: ClubSummaryType;
  /** undefined while loading; null when the balance read failed. */
  walletBalances: WalletBalance[] | null | undefined;
};

export function ClubLedgerSummary({ summary, walletBalances }: Props) {
  const walletDisplay = walletBalances
    ? selectWalletBalancesForDisplay(walletBalances)
    : null;

  return (
    <Card>
      <CardHeader>
        <CardTitle>部全体集計</CardTitle>
      </CardHeader>
      <CardContent className="space-y-4">
        {/* Income / Expense / Balance */}
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div className="bg-muted rounded p-4">
            <div className="text-sm text-muted-foreground">部全体収入</div>
            <div className="text-xl font-semibold text-income">
              {formatCurrency(summary.income)}
            </div>
          </div>
          <div className="bg-muted rounded p-4">
            <div className="text-sm text-muted-foreground">部全体支出</div>
            <div className="text-xl font-semibold text-expense">
              {formatCurrency(summary.expense)}
            </div>
          </div>
          <div className="bg-muted rounded p-4">
            <div className="text-sm text-muted-foreground">収支差額</div>
            <div
              className={`text-xl font-semibold ${summary.balance < 0 ? "text-expense" : ""}`}
            >
              {formatCurrency(summary.balance)}
            </div>
          </div>
        </div>

        {/* Wallet balances */}
        {walletDisplay ? (
          <div className="space-y-2">
            <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
              {walletDisplay.wallets.map((wallet) => (
                <div key={wallet.id} className="bg-muted rounded p-4">
                  <div className="text-sm text-muted-foreground">
                    {wallet.name}残高
                    {!wallet.is_active && "（停止中）"}
                  </div>
                  <div
                    className={`text-xl font-semibold ${wallet.balance < 0 ? "text-expense" : ""}`}
                  >
                    {formatCurrency(wallet.balance)}
                  </div>
                </div>
              ))}
              <div className="bg-muted rounded p-4">
                <div className="text-sm text-muted-foreground">合計残高</div>
                <div
                  className={`text-xl font-semibold ${walletDisplay.total < 0 ? "text-expense" : ""}`}
                >
                  {formatCurrency(walletDisplay.total)}
                </div>
              </div>
            </div>
            <p className="text-xs text-muted-foreground">
              残高は全会計グループの取引（承認待ち・却下・削除済みを除く）を、選択年度の末日まで累計した額です。
            </p>
          </div>
        ) : (
          <div className="bg-muted rounded p-4 text-sm text-muted-foreground">
            {walletBalances === null
              ? "財布別残高を取得できませんでした。時間をおいて再度お試しください。"
              : "財布別残高を読み込み中です…"}
          </div>
        )}

        {/* Transfer total */}
        {summary.transferTotal > 0 && (
          <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
            <div className="bg-info rounded p-4">
              <div className="text-sm text-muted-foreground">
                当年度資金移動総額
              </div>
              <div className="text-xl font-semibold text-info-foreground">
                {formatCurrency(summary.transferTotal)}
              </div>
            </div>
          </div>
        )}
      </CardContent>
    </Card>
  );
}
