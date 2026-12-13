import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { readApplicantExpenseSubsidyItems, readEligiblePurchaseItems, readPurchaseLinks } from "@/lib/subsidy-purchase-data";
import { getCurrentUser, getCurrentRoles } from "@/lib/auth/context";
import { redirect } from "next/navigation";
import { reportError } from "@/lib/report-error";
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
import { TransactionStatusGuide } from "@/components/transaction/transaction-status-guide";
import { readApplications } from "@/lib/applications-data";
import {
  applicationFilterSchema,
  resolveVisibleGroup,
} from "@/lib/application-filters";
import { parseFilterParams } from "@/lib/filter-params";
import {
  LIST_PAGE_SIZE,
  buildPageHref,
  shouldResetToFirstPage,
  toURLSearchParams,
} from "@/lib/list-query";

const APPLICATIONS_PATH = "/applications";

export default async function ApplicationsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const currentParams = toURLSearchParams(await searchParams);

  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const { supabase, user } = auth;

  const parsedFilters = parseFilterParams(applicationFilterSchema, currentParams);

  const [access, allGroups, walletResult] = await Promise.all([
    getCurrentRoles(),
    getAccountingGroups(supabase),
    supabase.from("financial_accounts")
      .select("id, name, type, is_active, display_order")
      .order("display_order", { ascending: true })
      .order("id", { ascending: true }),
  ]);
  const accountingGroups = selectVisibleTeams(access, allGroups);
  // 見えない会計グループの ID が URL にあっても条件にしない
  const filters = resolveVisibleGroup(
    parsedFilters,
    accountingGroups.map((group) => group.id),
  );
  const { data: transactions, count, error: listError } = await readApplications(
    supabase,
    user.id,
    filters,
  );
  // 絞り込みや削除で件数が減り、開いたページに行がなくなった URL は先頭ページへ戻す
  if (shouldResetToFirstPage(filters.page, (transactions ?? []).length, listError)) {
    redirect(buildPageHref(APPLICATIONS_PATH, currentParams, 0));
  }
  const subsidyPurchaseEnabled = await isSubsidyPurchaseEnabled();
  // The checklist is supplementary: if its read fails, the page still renders and
  // the form's own refetch on open reports the problem.
  let applicantSubsidyItemsLoadError = false;
  const [eligiblePurchaseItems, applicantSubsidyItems] = subsidyPurchaseEnabled && !access.isTier7
    ? await Promise.all([
        readEligiblePurchaseItems(auth),
        readApplicantExpenseSubsidyItems(auth).catch((error: unknown) => {
          reportError(error, "expense subsidy checklist");
          applicantSubsidyItemsLoadError = true;
          return [];
        }),
      ])
    : [[], []];
  const links = await readPurchaseLinks(auth, (transactions ?? []).map((t) => t.id));
  const walletAccounts = walletResult.data ?? [];
  const canSelectWallet = canSelectTransactionWallet(access);
  const defaultCashWalletId = walletAccounts.find(
    (wallet) => wallet.type === "cash" && wallet.is_active,
  )?.id;
  const writableGroups = accountingGroups.filter((group) =>
    canFileTransactionInGroup(access, group),
  );

  const totalCount = count ?? 0;
  const page = filters.page;
  const offset = page * LIST_PAGE_SIZE;
  const totalPages = Math.ceil(totalCount / LIST_PAGE_SIZE);
  const hasPrev = page > 0;
  const hasNext = page < totalPages - 1;

  // テーブル用にデータを整形
  const tableData = (transactions || []).map((tx) => ({
    id: tx.id,
    version: tx.version,
    approved_at: tx.approved_at,
    approved_by: tx.approved_by,
    subsidy_link: links.get(tx.id),
    subsidy_item_id: tx.subsidy_item_id,
    isCurrentFiscalYear: tx.fiscal_years?.is_current === true,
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
          applicantSubsidyItems={applicantSubsidyItems}
          financialAccounts={canSelectWallet ? walletAccounts : undefined}
          defaultFinancialAccountId={defaultCashWalletId}
          canSelectFinancialAccount={canSelectWallet}
          financialAccountLoadError={canSelectWallet && !!walletResult.error}
        /></div>}
      />

        <TransactionStatusGuide />

        <Card>
          <CardHeader>
            <CardTitle>あなたの申請一覧</CardTitle>
          </CardHeader>
          <CardContent>
            <ApplicationsTable
              transactions={tableData}
              totalCount={totalCount}
              accountingGroups={accountingGroups || []}
              access={access}
              actorId={user.id}
              financialAccounts={canSelectWallet ? walletAccounts : undefined}
              defaultFinancialAccountId={defaultCashWalletId}
              financialAccountLoadError={canSelectWallet && !!walletResult.error}
              subsidyPurchaseEnabled={subsidyPurchaseEnabled}
              applicantSubsidyItems={applicantSubsidyItems}
              applicantSubsidyItemsLoadError={applicantSubsidyItemsLoadError}
            />
          </CardContent>
        </Card>

        {totalPages > 1 && (
          <div className="flex items-center justify-between">
            <p className="text-sm text-muted-foreground">
              {totalCount}件中 {offset + 1}〜{Math.min(offset + LIST_PAGE_SIZE, totalCount)}件
            </p>
            <div className="flex gap-2">
              {hasPrev ? (
                <Button variant="outline" size="sm" asChild>
                  <Link href={buildPageHref(APPLICATIONS_PATH, currentParams, page - 1)}>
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
                  <Link href={buildPageHref(APPLICATIONS_PATH, currentParams, page + 1)}>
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
          applicantSubsidyItems={applicantSubsidyItems}
          financialAccounts={canSelectWallet ? walletAccounts : undefined}
          defaultFinancialAccountId={defaultCashWalletId}
          canSelectFinancialAccount={canSelectWallet}
          financialAccountLoadError={canSelectWallet && !!walletResult.error}
        /></div>}
    </PageShell>
  );
}
