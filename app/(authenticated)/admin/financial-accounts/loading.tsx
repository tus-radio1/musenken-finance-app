import { PageLoadingShell, SkeletonBlock } from "@/components/page-loading";

export default function FinancialAccountsLoading() {
  return (
    <PageLoadingShell>
      <div className="flex justify-between items-center">
        <SkeletonBlock className="h-8 w-36" />
        <SkeletonBlock className="h-10 w-24" />
      </div>
      <div className="rounded-lg border bg-card p-6 space-y-4">
        <SkeletonBlock className="h-5 w-48" />
        <SkeletonBlock className="h-40 w-full" />
      </div>
    </PageLoadingShell>
  );
}
