import { getCurrentProfile } from "@/lib/sidebar-data";
import { getCurrentUser } from "@/lib/auth/context";
import { redirect } from "next/navigation";
import { SettingsClient } from "./client-page";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { evaluatePasswordChangeState } from "@/lib/password-policy";

export default async function SettingsPage() {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");

  // getCurrentUser() は Auth サーバーから取得した最新の app_metadata を持つ
  const passwordState = evaluatePasswordChangeState(
    auth.user.app_metadata,
    new Date(),
  );
  const profile =
    passwordState.status === "ok" ? await getCurrentProfile() : null;

  return (
    <PageShell width="form">
      <PageHeader
        title="設定"
        description="アカウントの設定や外観を変更できます。"
      />
      <SettingsClient
        fullName={profile?.name || auth.user.user_metadata?.name || ""}
        passwordChangeRequired={passwordState.status !== "ok"}
        temporaryPasswordExpiresAt={
          passwordState.status === "ok" ? null : passwordState.expiresAt
        }
      />
    </PageShell>
  );
}
