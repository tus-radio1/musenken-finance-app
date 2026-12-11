import { getCurrentUser, getCurrentRoles } from "@/lib/auth/context";
import { redirect } from "next/navigation";
import {
  Card,
  CardContent,
} from "@/components/ui/card";
import { MembersTable, type MemberRow } from "@/components/members-table";
import { normalizeJoined } from "@/lib/roles/parse";
import { getAccountingUserId } from "@/lib/system-config";
import { fetchMemberProfiles, type MemberProfileRow } from "@/lib/profiles";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";

type MemberRole = {
  accounting_group_id?: string | null;
  name?: string | null;
};

type MemberRoleRow = {
  roles: MemberRole | MemberRole[] | null;
  user_id: string;
};

export default async function MembersManagementPage() {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const { supabase } = auth;
  const access = await getCurrentRoles();
  if (access.isTier7) redirect("/");

  const [profiles, { data: allUserRoles }, accountingUserId] = await Promise.all([
    fetchMemberProfiles(supabase),
    supabase.from("user_roles").select("user_id, roles(name, accounting_group_id)"),
    getAccountingUserId(),
  ]);

  const roleNamesByUser: Record<string, string[]> = {};
  (allUserRoles as MemberRoleRow[] | null | undefined)?.forEach((row) => {
    const userId: string = row.user_id;
    const roles = row.roles;

    const addRoleName = (role: MemberRole) => {
      if (!role) return;
      const name = role.name;
      if (!name) return;
      const list = roleNamesByUser[userId] || [];
      if (!list.includes(name)) list.push(name);
      roleNamesByUser[userId] = list;
    };

    normalizeJoined(roles).forEach(addRoleName);
  });

  const members: MemberRow[] = profiles
    // 共有の「会計」アカウントは ID で除外する。ロールで除外すると、
    // 「会計」ロールだけを持つ実在の部員まで隠れてしまう。
    .filter((profile: MemberProfileRow) => profile.id !== accountingUserId)
    .map((profile: MemberProfileRow) => {
      const names = roleNamesByUser[profile.id] || [];
      return {
        id: profile.id,
        name: profile.name,
        student_number: profile.student_number,
        grade: profile.grade,
        roles: names.length === 0 ? "一般部員" : names.join("、"),
      };
    });

  return (
    <PageShell>
      <PageHeader
        title="部員情報一覧"
        description="登録されているメンバーの基本情報を一覧表示します。"
      />
      <Card>
        <CardContent>
          <MembersTable members={members} />
        </CardContent>
      </Card>
    </PageShell>
  );
}
