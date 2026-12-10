import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { readEligiblePurchaseItems, readPurchaseLinks } from "@/lib/subsidy-purchase-data";
import { getCurrentUser, getCurrentRoles } from "@/lib/auth/context";
import { redirect } from "next/navigation";
import Link from "next/link";
import { TransactionForm } from "@/components/transaction-form";
import { ApplicationsTable } from "@/components/applications-table";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { selectVisibleTeams } from "@/lib/teams";
import { getAccountingGroups } from "@/lib/cache";
import {
  canCreateClubTransaction,
  canFileTransactionInGroup,
  canSelectTransactionWallet,
} from "@/lib/roles/permissions";
import { Button } from "@/components/ui/button";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";

const PAGE_SIZE = 50;

export default async function ApplicationsPage({
  searchParams,
}: {
  searchParams: Promise<{ page?: string }>;
}) {
  const params = await searchParams;

  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const { supabase, user } = auth;

  const page = Math.max(0, parseInt(params.page ?? "0", 10) || 0);
  const offset = page * PAGE_SIZE;

  const [access, allGroups, { data: transactions, count }, walletResult] = await Promise.all([
    getCurrentRoles(),
    getAccountingGroups(supabase),
    supabase.from("transactions")
      .select(
        "id, version, approved_by, approved_at, date, amount, description, transaction_kind, approval_status, rejected_reason, accounting_group_id, accounting_groups(name, type), financial_account_id, financial_accounts(name, is_active), receipt_url, remarks, created_by",
        { count: "exact" },
      )
      .eq("created_by", user.id).is("deleted_at", null).order("date", { ascending: false })
      .range(offset, offset + PAGE_SIZE - 1),
    supabase.from("financial_accounts")
      .select("id, name, type, is_active, display_order")
      .order("display_order", { ascending: true })
      .order("id", { ascending: true }),
  ]);
  const subsidyPurchaseEnabled = await isSubsidyPurchaseEnabled();
  const eligiblePurchaseItems = subsidyPurchaseEnabled ? await readEligiblePurchaseItems(auth) : [];
  const links = await readPurchaseLinks(auth, (transactions ?? []).map((t) => t.id));
  const walletAccounts = walletResult.data ?? [];
  const canSelectWallet = canSelectTransactionWallet(access);
  const defaultCashWalletId = walletAccounts.find(
    (wallet) => wallet.type === "cash" && wallet.is_active,
  )?.id;
  const accountingGroups = selectVisibleTeams(access, allGroups);
  const writableGroups = accountingGroups.filter((group) =>
    canFileTransactionInGroup(access, group),
  );

  const totalCount = count ?? 0;
  const totalPages = Math.ceil(totalCount / PAGE_SIZE);
  const hasPrev = page > 0;
  const hasNext = page < totalPages - 1;

  // テーブル用にデータを整形
  const tableData = (transactions || []).map((tx) => ({
    id: tx.id,
    version: tx.version,
    approved_at: tx.approved_at,
    approved_by: tx.approved_by,
    subsidy_link: links.get(tx.id),
    transaction_kind: tx.transaction_kind,
    isReadOnly:
      tx.accounting_groups?.type === "club" && !canCreateClubTransaction(access),
    date: tx.date,
    amount: tx.amount,
    description: tx.description,
    approval_status: tx.approval_status,
    rejected_reason: tx.rejected_reason,
    accounting_group_id: tx.accounting_group_id || undefined,
    financial_account_id: tx.financial_account_id,
    financial_account_name: tx.financial_accounts?.name ?? null,
    financial_account_is_active: tx.financial_accounts?.is_active ?? null,
    accounting_group_name: tx.accounting_groups?.name || "-",
    receipt_url: tx.receipt_url || null,
    receipt_public_url: getReceiptViewUrl(tx.receipt_url),
    remarks: tx.remarks || null,
    created_by: tx.created_by,
  }));

  return (
    <PageShell>
      <PageHeader
        title="経費申請"
        description="無線研での活動費を経費として申請できます。"
        actions={!access.isTier7 && <div className="hidden md:block"><TransactionForm
          categories={writableGroups}
          subsidyPurchaseEnabled={subsidyPurchaseEnabled}
          eligiblePurchaseItems={eligiblePurchaseItems}
          financialAccounts={canSelectWallet ? walletAccounts : undefined}
          defaultFinancialAccountId={defaultCashWalletId}
          canSelectFinancialAccount={canSelectWallet}
          financialAccountLoadError={canSelectWallet && !!walletResult.error}
        /></div>}
      />

        <Card>
          <CardHeader>
            <CardTitle>あなたの申請一覧</CardTitle>
          </CardHeader>
          <CardContent>
            <ApplicationsTable
              transactions={tableData}
              accountingGroups={accountingGroups || []}
              access={access}
              actorId={user.id}
              financialAccounts={canSelectWallet ? walletAccounts : undefined}
              defaultFinancialAccountId={defaultCashWalletId}
              financialAccountLoadError={canSelectWallet && !!walletResult.error}
            />
          </CardContent>
        </Card>

        {totalPages > 1 && (
          <div className="flex items-center justify-between">
            <p className="text-sm text-muted-foreground">
              {totalCount}件中 {offset + 1}〜{Math.min(offset + PAGE_SIZE, totalCount)}件
            </p>
            <div className="flex gap-2">
              {hasPrev ? (
                <Button variant="outline" size="sm" asChild>
                  <Link href={`/applications?page=${page - 1}`}>
                    前へ
                  </Link>
                </Button>
              ) : (
                <Button variant="outline" size="sm" disabled>
                  前へ
                </Button>
              )}
              {hasNext ? (
                <Button variant="outline" size="sm" asChild>
                  <Link href={`/applications?page=${page + 1}`}>
                    次へ
                  </Link>
                </Button>
              ) : (
                <Button variant="outline" size="sm" disabled>
                  次へ
                </Button>
              )}
            </div>
          </div>
        )}

        {!access.isTier7 && <div className="md:hidden"><TransactionForm
          categories={writableGroups}
          subsidyPurchaseEnabled={subsidyPurchaseEnabled}
          eligiblePurchaseItems={eligiblePurchaseItems}
          financialAccounts={canSelectWallet ? walletAccounts : undefined}
          defaultFinancialAccountId={defaultCashWalletId}
          canSelectFinancialAccount={canSelectWallet}
          financialAccountLoadError={canSelectWallet && !!walletResult.error}
        /></div>}
    </PageShell>
  );
}
