import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { readEligiblePurchaseItems } from "@/lib/subsidy-purchase-data";
import { SubsidyPurchaseEntry } from "@/components/subsidy/purchase-entry";
import { getCurrentUser, getCurrentRoles } from "@/lib/auth/context";
import { redirect } from "next/navigation";
import Link from "next/link";
import { SubsidyForm } from "@/components/subsidy-form";
import { SubsidyItemsTable } from "@/components/subsidy-items-table";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { isAdmin } from "@/lib/roles/permissions";
import { Button } from "@/components/ui/button";
import { getReceiptViewUrl } from "@/lib/receipt-url";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { ErrorState } from "@/components/feedback/error-state";
import { SubsidyStatusGuide } from "@/components/subsidy/subsidy-status-guide";
import { readMySubsidyItems } from "@/lib/subsidy-items-data";
import { subsidyItemFilterSchema } from "@/lib/subsidy-item-filters";
import { parseFilterParams } from "@/lib/filter-params";
import {
  LIST_PAGE_SIZE,
  RANGE_NOT_SATISFIABLE_CODE,
  buildPageHref,
  toURLSearchParams,
} from "@/lib/list-query";

const SUBSIDIES_PATH = "/subsidies";

export default async function SubsidiesPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const currentParams = toURLSearchParams(await searchParams);

  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const { supabase, user } = auth;

  const profileId = user.id;

  if (!profileId) {
    return (
      <PageShell>
        <PageHeader title="プロフィールが見つかりません" />
        <ErrorState description="ユーザープロフィールが登録されていません。管理者に連絡してください。" />
      </PageShell>
    );
  }

  const filters = parseFilterParams(subsidyItemFilterSchema, currentParams);

  const [access, { data: accountingGroups }, { data: subsidyItems, count, error: listError }] =
    await Promise.all([
      getCurrentRoles(),
      supabase.from("accounting_groups").select("id, name")
        .eq("is_active", true).order("name"),
      readMySubsidyItems(supabase, profileId, filters),
    ]);
  // 絞り込み後に件数が減り、ページが範囲外になった URL は先頭ページへ戻す
  if (listError?.code === RANGE_NOT_SATISFIABLE_CODE && filters.page > 0) {
    redirect(buildPageHref(SUBSIDIES_PATH, currentParams, 0));
  }
  const isGlobalAdmin = isAdmin(access);
  const purchaseEnabled = !access.isTier7 && await isSubsidyPurchaseEnabled();
  const purchaseItems = purchaseEnabled ? await readEligiblePurchaseItems(auth) : [];

  const totalCount = count ?? 0;
  const page = filters.page;
  const offset = page * LIST_PAGE_SIZE;
  const totalPages = Math.ceil(totalCount / LIST_PAGE_SIZE);
  const hasPrev = page > 0;
  const hasNext = page < totalPages - 1;

  // テーブル用にデータを整形
  const tableData = (subsidyItems || []).map((item) => ({
    id: item.id,
    ledger_mode: item.ledger_mode,
    version: item.version,
    filing_locked: item.filing_locked,
    category: item.category,
    term: item.term,
    expense_type: item.expense_type,
    income_type: item.income_type,
    name: item.name,
    requested_amount: item.requested_amount,
    approved_amount: item.approved_amount,
    status: item.status,
    accounting_group_id: item.accounting_group_id || undefined,
    accounting_group_name: item.accounting_groups?.name || "-",
    created_at: item.created_at || "",
    usage_period: item.usage_period || null,
    date: item.date || null,
    justification: item.justification || null,
    remarks: item.remarks || null,
    receipt_url: item.receipt_url || null,
    receipt_public_url: getReceiptViewUrl(item.receipt_url),
    evidence_url: item.evidence_url || null,
    evidence_public_url: getReceiptViewUrl(item.evidence_url),
  }));

  // 集計: 種別ごとの件数
  const categoryCounts = {
    activity: tableData.filter((i) => i.category === "activity").length,
    league: tableData.filter((i) => i.category === "league").length,
    special: tableData.filter((i) => i.category === "special").length,
  };
  const pendingCount = tableData.filter((i) => i.status === "pending").length;
  const totalRequested = tableData.reduce(
    (sum, i) => sum + i.requested_amount,
    0,
  );

  const formatCurrency = (amount: number) =>
    new Intl.NumberFormat("ja-JP", {
      style: "currency",
      currency: "JPY",
    }).format(amount);

  return (
    <PageShell>
      <PageHeader
        title="支援金申請"
        description="課外活動支援金等の申請と履歴を管理します。"
        actions={!access.isTier7 && <div className="hidden md:block"><SubsidyForm categories={accountingGroups || []} /></div>}
      />

        {/* 集計カード */}
        <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
          <Card>
            <CardContent className="pt-4 pb-3 px-4">
              <div className="text-xs text-muted-foreground">受付中</div>
              <div className="text-2xl font-bold text-warning-foreground">
                {pendingCount}件
              </div>
            </CardContent>
          </Card>
          <Card>
            <CardContent className="pt-4 pb-3 px-4">
              <div className="text-xs text-muted-foreground">
                申請合計金額
              </div>
              <div className="text-lg font-bold">
                {formatCurrency(totalRequested)}
              </div>
            </CardContent>
          </Card>
          <Card>
            <CardContent className="pt-4 pb-3 px-4">
              <div className="text-xs text-muted-foreground">
                活動 / 連盟 / 特別
              </div>
              <div className="text-lg font-bold">
                {categoryCounts.activity} / {categoryCounts.league} /{" "}
                {categoryCounts.special}
              </div>
            </CardContent>
          </Card>
          <Card>
            <CardContent className="pt-4 pb-3 px-4">
              <div className="text-xs text-muted-foreground">
                全申請数
              </div>
              <div className="text-2xl font-bold">
                {tableData.length}件
              </div>
            </CardContent>
          </Card>
        </div>

        <SubsidyStatusGuide />
        {purchaseItems.length > 0 && <section aria-label="支援金の購入登録" className="space-y-2">
          {purchaseItems.map((item) => <SubsidyPurchaseEntry key={item.id} item={item} items={purchaseItems} groups={accountingGroups ?? []} />)}
        </section>}

        <Card>
          <CardHeader>
            <CardTitle>あなたの支援金申請一覧</CardTitle>
          </CardHeader>
          <CardContent>
            <SubsidyItemsTable
              items={tableData}
              totalCount={totalCount}
              accountingGroups={accountingGroups || []}
              isGlobalAdmin={isGlobalAdmin}
              isReadOnly={access.isTier7}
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
                  <Link href={buildPageHref(SUBSIDIES_PATH, currentParams, page - 1)}>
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
                  <Link href={buildPageHref(SUBSIDIES_PATH, currentParams, page + 1)}>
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

        {!access.isTier7 && <div className="md:hidden"><SubsidyForm categories={accountingGroups || []} /></div>}
    </PageShell>
  );
}
