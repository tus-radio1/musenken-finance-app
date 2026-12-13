import { redirect } from "next/navigation";
import { getCurrentRoles, getCurrentUser } from "@/lib/auth/context";
import { isAdmin } from "@/lib/roles/permissions";
import { sentryOptions } from "@/lib/sentry-options";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { AccessDenied } from "@/components/feedback/access-denied";
import { MonitoringCheck } from "./_components/monitoring-check";

export default async function MonitoringCheckPage() {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");

  const access = await getCurrentRoles();
  if (access.isTier7) redirect("/");

  if (!isAdmin(access)) {
    return (
      <PageShell width="form">
        <PageHeader title="エラー通知の確認" />
        <AccessDenied description="このページは管理者のみアクセス可能です。" />
      </PageShell>
    );
  }

  return (
    <PageShell width="form">
      <PageHeader
        title="エラー通知の確認"
        description="エラーが Sentry に届き、通知メールが送られることを確認します。ボタンを押すと、わざとエラーを発生させます。"
      />
      <p className="text-sm text-muted-foreground">
        {sentryOptions.enabled
          ? "Sentry は有効です。"
          : "Sentry は無効です（DSN が設定されていないため、エラーは送信されません）。"}
      </p>
      <MonitoringCheck />
    </PageShell>
  );
}
