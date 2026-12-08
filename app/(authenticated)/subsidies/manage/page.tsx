import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { canLinkExistingPurchase } from "@/lib/roles/permissions";
import { LinkExistingPurchaseDialog } from "@/components/subsidy/link-existing-purchase-dialog";
import { SubsidyPurchaseEntry } from "@/components/subsidy/purchase-entry";
import { readAllSubsidies, readProfilesList } from "@/lib/subsidies-data";
import { readEligibleManagerPurchaseItems } from "@/lib/subsidy-purchase-data";
import { readItemFilings, readLinkedItemDetails, type ItemFiling, type LinkedItemDetail } from "@/lib/subsidy-filing-data";
import { getCurrentUser, getCurrentRoles } from "@/lib/auth/context";
import type { AuthContext } from "@/lib/auth/types";
import { redirect } from "next/navigation";
import { SubsidiesManageClientPage } from "./client-page";
import { FiscalYearSelector } from "@/components/fiscal-year-selector";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { AccessDenied } from "@/components/feedback/access-denied";
import { ErrorState } from "@/components/feedback/error-state";

export default async function SubsidiesManagePage({
  searchParams,
}: {
  searchParams: Promise<{ year?: string }>;
}) {
  // Uses createClient() with RLS - role-based access is enforced by RLS policies
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const { supabase } = auth;
  const access = await getCurrentRoles();
  if (access.isTier7) redirect("/");
  const params = await searchParams;

  // Fetch fiscal years for year selector
  const [{ data: fiscalYears }, profilesResult, groupsResult] = await Promise.all([
    supabase.from("fiscal_years").select("year, is_current").order("year", { ascending: false }),
    readProfilesList(auth),
    supabase.from("accounting_groups").select("id, name").order("name"),
  ]);

  // Determine selected year
  const selectedYearParam = params.year;
  let selectedYear: number | undefined;

  if (selectedYearParam) {
    const parsedYear = parseInt(selectedYearParam, 10);
    if (Number.isFinite(parsedYear)) {
      selectedYear = parsedYear;
    }
  }

  // Fallback to current or latest fiscal year if no valid selected year from params
  if (selectedYear === undefined) {
    const currentFY = fiscalYears?.find((fy) => fy.is_current);
    selectedYear = currentFY?.year ?? undefined;
    if (!selectedYear && fiscalYears && fiscalYears.length > 0) {
      selectedYear = fiscalYears[0]?.year ?? undefined;
    }
  }

  const isCurrentFY =
    fiscalYears?.find((fy) => fy.year === selectedYear)?.is_current ??
    false;

  const purchaseEnabled = canLinkExistingPurchase(access) && await isSubsidyPurchaseEnabled();
  const purchaseItems = purchaseEnabled ? await readEligibleManagerPurchaseItems(auth) : [];
  const result = await readAllSubsidies(auth, access, selectedYear);

  const isAdmin = result.isAdmin || false;
  const isReadOnly = !isCurrentFY && !isAdmin;
  const linked = result.error ? { details: null, filings: null } : await readLinkedData(auth, result.data ?? []);

  if (result.error) {
    return (
      <PageShell>
        <PageHeader title="支援金管理" />
        {result.error.includes("権限") ? (
          <AccessDenied description="このページは会計またはAdmin権限を持つユーザーのみアクセスできます。" />
        ) : (
          <ErrorState
            title="支援金データを読み込めませんでした"
            description="支援金申請データの取得中にエラーが発生しました。時間をおいて再度お試しください。"
          />
        )}
      </PageShell>
    );
  }

  return (
    <PageShell>
      <PageHeader
        title="支援金管理"
        actions={
          <FiscalYearSelector
            fiscalYears={(fiscalYears || []).map((fy) => ({ ...fy, is_current: fy.is_current ?? false }))}
            selectedYear={selectedYear}
            basePath="/subsidies/manage"
          />
        }
      />
        {isReadOnly && (
          <div className="rounded-md border border-warning/50 bg-warning px-4 py-3 text-sm text-warning-foreground">
            過年度データのため閲覧専用です
          </div>
        )}
        {purchaseItems.map((item) => item.accounting_group_id && <LinkExistingPurchaseDialog key={item.id} item={item} />)}
        {!!purchaseItems.length && <section className="mt-6 space-y-2">
          <h2 className="text-lg font-semibold">購入記録</h2>
          {purchaseItems.map((item) => <SubsidyPurchaseEntry key={item.id} item={item} items={purchaseItems}
            groups={(groupsResult.data ?? []).map((group) => ({ id: group.id, name: group.name }))} managerContext />)}
        </section>}
        <SubsidiesManageClientPage
          key={selectedYear}
          initialData={result.data || []}
          profiles={profilesResult.data || []}
          accountingGroups={groupsResult.data || []}
          isAdmin={isAdmin}
          isReadOnly={isReadOnly}
          linkedDetails={linked.details}
          linkedFilings={linked.filings}
        />
    </PageShell>
  );
}

/**
 * Purchases and filing history of the listed linked items only. Legacy rows
 * read nothing new; a failed read becomes an error state per section.
 */
async function readLinkedData(
  auth: AuthContext,
  items: { id: string; ledger_mode: string }[],
): Promise<{ details: Record<string, LinkedItemDetail> | null; filings: Record<string, ItemFiling[]> | null }> {
  const ids = items.filter((item) => item.ledger_mode === "linked").map((item) => item.id);
  if (!ids.length) return { details: {}, filings: {} };
  const [details, filings] = await Promise.allSettled([readLinkedItemDetails(auth, ids), readItemFilings(auth, ids)]);
  if (details.status === "rejected") console.error("[subsidies/manage] Linked purchase read failed", details.reason);
  if (filings.status === "rejected") console.error("[subsidies/manage] Filing read failed", filings.reason);
  return {
    details: details.status === "fulfilled" ? details.value : null,
    filings: filings.status === "fulfilled" ? filings.value : null,
  };
}
