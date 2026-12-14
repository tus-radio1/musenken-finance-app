import { redirect } from "next/navigation";
import { getCurrentRoles, getCurrentUser } from "@/lib/auth/context";
import { canManageCashCounts } from "@/lib/roles/permissions";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { AccessDenied } from "@/components/feedback/access-denied";
import { EmptyState } from "@/components/feedback/empty-state";
import { ErrorState } from "@/components/feedback/error-state";
import { emptyYen, parseForeignItems, type CashCountRecord } from "@/lib/cash-count";
import { formatDateForDatabase } from "@/lib/date";
import { reportError } from "@/lib/report-error";
import { CashCountCard } from "./_components/cash-count-card";
import { CashCountFormDialog } from "./_components/cash-count-form-dialog";

const PAGE_TITLE = "金庫の枚数";

export default async function CashBoxPage() {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const access = await getCurrentRoles();
  if (!canManageCashCounts(access)) {
    return (
      <PageShell>
        <PageHeader title={PAGE_TITLE} />
        <AccessDenied description="このページは会計または管理者のみアクセスできます。" />
      </PageShell>
    );
  }

  const { data: rows, error } = await auth.supabase
    .from("cash_counts")
    .select("*")
    .order("counted_on", { ascending: false })
    .order("created_at", { ascending: false });
  if (error) {
    reportError(error, "cash-box cash_counts read failed");
    return (
      <PageShell>
        <PageHeader title={PAGE_TITLE} />
        <ErrorState description="金庫の枚数を取得できませんでした。時間をおいて再度お試しください。" />
      </PageShell>
    );
  }

  const records: CashCountRecord[] = (rows ?? []).map((row) => ({
    id: row.id,
    countedOn: row.counted_on,
    yen: {
      ...emptyYen(),
      yen_10000: row.yen_10000,
      yen_5000: row.yen_5000,
      yen_2000: row.yen_2000,
      yen_1000: row.yen_1000,
      yen_500: row.yen_500,
      yen_100: row.yen_100,
      yen_50: row.yen_50,
      yen_10: row.yen_10,
      yen_5: row.yen_5,
      yen_1: row.yen_1,
    },
    foreignItems: parseForeignItems(row.foreign_items),
    note: row.note,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }));

  // One call for every distinct date. A failure hides only the comparison, not the counts.
  const dates = [...new Set(records.map((record) => record.countedOn))];
  const balances = new Map<string, number>();
  if (dates.length > 0) {
    const { data, error: balanceError } = await auth.supabase.rpc("get_cash_balances_as_of", {
      p_dates: dates,
    });
    if (balanceError) {
      reportError(balanceError, "cash-box get_cash_balances_as_of failed");
    } else {
      for (const row of data ?? []) balances.set(row.as_of, Number(row.balance));
    }
  }

  return (
    <PageShell>
      <PageHeader
        title={PAGE_TITLE}
        description="金庫の紙幣・硬貨を数えた結果を日付ごとに記録し、台帳の金庫残高と比べます。"
        actions={<CashCountFormDialog mode="create" today={formatDateForDatabase(new Date())} />}
      />
      {records.length === 0 ? (
        <EmptyState message="まだ記録がありません。「枚数を登録」から最初の記録を追加してください。" />
      ) : (
        <div className="space-y-6">
          {records.map((record) => (
            <CashCountCard
              key={record.id}
              record={record}
              ledgerBalance={balances.get(record.countedOn) ?? null}
            />
          ))}
        </div>
      )}
    </PageShell>
  );
}
