import { describe, expect, it } from "vitest";
import { bottomNavItems, buildNavItems } from "@/lib/navigation";
import { buildRoleAccess } from "@/lib/roles/parse";

function accessOf(roles: { name: string; type: string }[]) {
  return buildRoleAccess(roles.map((role) => ({ ...role, accountingGroupId: null })));
}

const ADMIN = accessOf([{ name: "Local Admin", type: "admin" }]);
const MEMBER = accessOf([{ name: "member", type: "general" }]);
// 仮部員 is a Tier 7 role: no ledger or member directory.
const PROVISIONAL = accessOf([{ name: "仮部員", type: "general" }]);

function hrefs(items: { href: string }[]): string[] {
  return items.map((item) => item.href);
}

describe("buildNavItems", () => {
  it("lists every entry, in display order, for an admin who may see audit logs", () => {
    const items = buildNavItems({ access: ADMIN, showAuditLogs: true });

    expect(hrefs(items)).toEqual([
      "/",
      "/applications",
      "/subsidies",
      "/ledger",
      "/members",
      "/budget",
      "/cash-box",
      "/subsidies/manage",
      "/members/manage",
      "/admin/financial-accounts",
      "/audit-logs",
      "/settings",
    ]);
  });

  it("hides the audit log entry unless the layout allows it", () => {
    const items = buildNavItems({ access: ADMIN, showAuditLogs: false });

    expect(hrefs(items)).not.toContain("/audit-logs");
  });

  it("shows an ordinary member the shared pages and none of the management pages", () => {
    const items = buildNavItems({ access: MEMBER, showAuditLogs: false });

    expect(hrefs(items)).toEqual(["/", "/applications", "/subsidies", "/ledger", "/members", "/settings"]);
  });

  it("hides the ledger and member directory from a Tier 7 user", () => {
    const items = buildNavItems({ access: PROVISIONAL, showAuditLogs: false });

    expect(hrefs(items)).toEqual(["/", "/applications", "/subsidies", "/settings"]);
  });
});

describe("bottomNavItems", () => {
  it("takes home, ledger and members from the same list as the sidebar", () => {
    const items = buildNavItems({ access: ADMIN, showAuditLogs: true });

    expect(bottomNavItems(items).map(({ href, label }) => [href, label])).toEqual([
      ["/", "ホーム"],
      ["/ledger", "出納帳"],
      ["/members", "部員情報"],
    ]);
  });

  it("drops entries the sidebar already hid, so the two navigations cannot disagree", () => {
    const items = buildNavItems({ access: PROVISIONAL, showAuditLogs: false });

    expect(hrefs(bottomNavItems(items))).toEqual(["/"]);
  });

  it("returns an empty list for an empty input", () => {
    expect(bottomNavItems([])).toEqual([]);
  });
});
