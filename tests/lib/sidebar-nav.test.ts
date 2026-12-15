import { describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import type { SidebarData } from "@/lib/sidebar-types";

vi.mock("next/navigation", () => ({ usePathname: () => "/" }));
const { useSidebarData } = await import("@/lib/use-sidebar-data");
// The hook only reads usePathname (mocked above), so it can run outside a component.
const readSidebar = useSidebarData;

function navHrefs(roles: { name: string; type: string }[]): string[] {
  const data: SidebarData = {
    roleNames: roles.map((role) => role.name),
    roleTypes: roles.map((role) => role.type),
    access: buildRoleAccess(roles.map((role) => ({ ...role, accountingGroupId: null }))),
    showAuditLogs: false,
    userProfile: null,
    pendingSubsidies: [],
  };
  return readSidebar(data).navItems.map((item) => item.href);
}

describe("sidebar wallet management entry", () => {
  it("shows 財布の管理 to admins", () => {
    expect(navHrefs([{ name: "Local Admin", type: "admin" }])).toContain("/admin/financial-accounts");
  });

  it.each([
    ["会計", [{ name: "会計", type: "accounting" }]],
    ["部長", [{ name: "部長", type: "general" }]],
    ["an ordinary member", [{ name: "member", type: "general" }]],
  ])("hides it from %s", (_label, roles) => {
    expect(navHrefs(roles)).not.toContain("/admin/financial-accounts");
  });
});
