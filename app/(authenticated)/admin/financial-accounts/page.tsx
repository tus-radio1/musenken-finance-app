import { redirect } from "next/navigation";
import { getCurrentRoles, getCurrentUser } from "@/lib/auth/context";
import { canManageFinancialAccounts } from "@/lib/roles/permissions";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { AccessDenied } from "@/components/feedback/access-denied";
import { EmptyState } from "@/components/feedback/empty-state";
import { ErrorState } from "@/components/feedback/error-state";
import { Badge } from "@/components/ui/badge";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  DEACTIVATION_BLOCK_HINTS,
  deactivationBlock,
  financialAccountTypeLabel,
  findDefaultCashWalletId,
  type ManagedWallet,
} from "@/lib/financial-accounts";
import { formatCurrency } from "@/lib/format";
import { readWalletBalances } from "@/lib/ledger-data";
import { reportError } from "@/lib/report-error";
import { WalletActiveButton } from "./_components/wallet-active-button";
import { WalletFormDialog } from "./_components/wallet-form-dialog";

const PAGE_TITLE = "財布の管理";

export default async function FinancialAccountsPage() {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const access = await getCurrentRoles();
  if (access.isTier7) redirect("/");
  if (!canManageFinancialAccounts(access)) {
    return (
      <PageShell>
        <PageHeader title={PAGE_TITLE} />
        <AccessDenied description="このページは管理者のみアクセス可能です。" />
      </PageShell>
    );
  }

  const { data: rows, error } = await auth.supabase
    .from("financial_accounts")
    .select("id, name, type, is_active, display_order")
    .order("display_order", { ascending: true })
    .order("id", { ascending: true });
  if (error) {
    reportError(error, "financial-accounts read failed");
    return (
      <PageShell>
        <PageHeader title={PAGE_TITLE} />
        <ErrorState description="財布の一覧を取得できませんでした。時間をおいて再度お試しください。" />
      </PageShell>
    );
  }

  const wallets: ManagedWallet[] = rows ?? [];
  const defaultCashWalletId = findDefaultCashWalletId(wallets);

  // A failed balance read hides only the balances: the DB still refuses a deactivation with a balance.
  const balanceRows = await readWalletBalances(auth.supabase);
  const balances = balanceRows ? new Map(balanceRows.map((row) => [row.id, row.balance])) : null;

  return (
    <PageShell>
      <PageHeader
        title={PAGE_TITLE}
        description="お金の置き場所（金庫・銀行口座など）の追加、名前の変更、停止・再開を行います。"
        actions={<WalletFormDialog mode="create" />}
      />
      <ul className="list-disc space-y-1 pl-5 text-sm text-muted-foreground">
        <li>追加した財布は並び順の最後に入ります。種別と並び順は、追加後に変更できません。</li>
        <li>
          停止できるのは、残高が 0 円の財布だけです。残高がある場合は、先に出納帳の資金移動で別の財布へ移してください。
        </li>
        <li>有効な金庫は必ず 1 つ残ります。最後の有効な金庫は停止できません。</li>
        <li>
          既定の金庫（有効な金庫のうち先頭のもの）には、部員が申請した経費が記録されます。
        </li>
        <li>財布は削除できません。停止した財布は、いつでも再開できます。</li>
      </ul>
      {wallets.length === 0 ? (
        <EmptyState message="財布がありません。「追加」から最初の財布を作成してください。" />
      ) : (
        <>
          {balances === null && (
            <p role="alert" className="text-sm text-destructive">
              残高を取得できませんでした。残高が 0 円でない財布は、停止しようとするとエラーになります。
            </p>
          )}
          <Table aria-label="財布の一覧">
            <TableHeader>
              <TableRow>
                <TableHead>名前</TableHead>
                <TableHead>種別</TableHead>
                <TableHead>状態</TableHead>
                <TableHead className="text-right">現在の残高</TableHead>
                <TableHead>操作</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {wallets.map((wallet) => {
                const balance = balances?.get(wallet.id) ?? null;
                const block = deactivationBlock(wallet, wallets, balance);
                return (
                  <TableRow key={wallet.id} data-testid="wallet-row">
                    <TableCell className="font-medium">
                      <span className="break-all">{wallet.name}</span>
                      {wallet.id === defaultCashWalletId && (
                        <Badge variant="info" className="ml-2">既定の金庫</Badge>
                      )}
                    </TableCell>
                    <TableCell>{financialAccountTypeLabel(wallet.type)}</TableCell>
                    <TableCell>
                      <Badge variant={wallet.is_active ? "success" : "neutral"}>
                        {wallet.is_active ? "有効" : "停止中"}
                      </Badge>
                    </TableCell>
                    <TableCell className="text-right tabular-nums">
                      {balance === null ? "—" : formatCurrency(balance)}
                    </TableCell>
                    <TableCell>
                      <div className="flex flex-wrap items-start gap-2">
                        <WalletFormDialog mode="rename" wallet={{ id: wallet.id, name: wallet.name }} />
                        <WalletActiveButton
                          id={wallet.id}
                          name={wallet.name}
                          isActive={wallet.is_active}
                          blockedReason={block ? DEACTIVATION_BLOCK_HINTS[block] : undefined}
                        />
                      </div>
                    </TableCell>
                  </TableRow>
                );
              })}
            </TableBody>
          </Table>
        </>
      )}
    </PageShell>
  );
}
