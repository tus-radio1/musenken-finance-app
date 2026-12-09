import Link from "next/link";
import { redirect } from "next/navigation";
import { getCurrentUser, getCurrentRoles } from "@/lib/auth/context";
import { canManageSubsidies } from "@/lib/roles/permissions";
import { readSubsidyConversionInventory } from "@/lib/subsidy-conversion-data";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { ErrorState } from "@/components/feedback/error-state";
import { ConversionInventory } from "./client-page";

export default async function ConversionPage() {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const access = await getCurrentRoles();
  if (access.isTier7 || !canManageSubsidies(access)) redirect("/");
  const inventory = await readSubsidyConversionInventory(auth);
  const [profiles, groups] = await Promise.all([
    auth.supabase.from("profiles").select("id, name"),
    auth.supabase.from("accounting_groups").select("id, name"),
  ]);
  return (
    <PageShell>
      <PageHeader title="旧方式からの移行" actions={<Link href="/subsidies/manage">支援金管理に戻る</Link>} />
      {inventory ? <ConversionInventory inventory={inventory}
        profiles={Object.fromEntries((profiles.data ?? []).map(({ id, name }) => [id, name]))}
        groups={Object.fromEntries((groups.data ?? []).map(({ id, name }) => [id, name]))} />
        : <ErrorState title="移行対象を取得できませんでした" description="ページを再読み込みしてください。" />}
    </PageShell>
  );
}
