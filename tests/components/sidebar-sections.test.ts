import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { buildNavItems } from "@/lib/navigation";
import { buildRoleAccess } from "@/lib/roles/parse";

vi.mock("@/components/user-nav", () => ({
  UserNav: () => createElement("button", null, "アカウント"),
}));
const { PendingSubsidyList, SidebarAccount, SidebarNavList } = await import(
  "@/components/sidebar/sidebar-sections"
);

const MEMBER_ITEMS = buildNavItems({
  access: buildRoleAccess([{ name: "member", type: "general", accountingGroupId: null }]),
  showAuditLogs: false,
});

describe("SidebarNavList", () => {
  it("links every item and marks only the current page", () => {
    const html = renderToStaticMarkup(
      createElement(SidebarNavList, { items: MEMBER_ITEMS, pathname: "/ledger" }),
    );

    expect(html.match(/<a\b/g)).toHaveLength(MEMBER_ITEMS.length);
    expect(html.match(/aria-current="page"/g)).toHaveLength(1);
    const current = html.match(/<a\b[^>]*aria-current="page"[^>]*>/)?.[0];
    expect(current).toContain('href="/ledger"');
  });

  it("marks nothing when the current path is not a navigation entry", () => {
    const html = renderToStaticMarkup(
      createElement(SidebarNavList, { items: MEMBER_ITEMS, pathname: "/subsidies/manage/conversion" }),
    );

    expect(html).not.toContain("aria-current");
  });
});

describe("PendingSubsidyList", () => {
  it("renders nothing when no subsidy is open", () => {
    expect(renderToStaticMarkup(createElement(PendingSubsidyList, { subsidies: [] }))).toBe("");
  });

  it("lists each open subsidy with its requested amount", () => {
    const html = renderToStaticMarkup(
      createElement(PendingSubsidyList, {
        subsidies: [
          { id: "s1", name: "アンテナ", category: null, requested_amount: 12000, status: "pending" },
          { id: "s2", name: null, category: null, requested_amount: null, status: "pending" },
        ],
      }),
    );

    expect(html).toContain("受付中の支援金");
    expect(html).toContain("アンテナ");
    expect(html).toContain("12,000");
  });
});

describe("SidebarAccount", () => {
  it("shows the user's roles and name", () => {
    const html = renderToStaticMarkup(
      createElement(SidebarAccount, {
        roleNames: ["会計", "部長"],
        isLoadingRoles: false,
        userProfile: { full_name: "山田太郎" } as never,
      }),
    );

    expect(html).toContain("あなたの役職");
    expect(html).toContain("会計");
    expect(html).toContain("部長");
    expect(html).toContain("山田太郎");
  });

  it("says so when the user has no role, and omits the account row without a profile", () => {
    const html = renderToStaticMarkup(
      createElement(SidebarAccount, { roleNames: [], isLoadingRoles: false, userProfile: null }),
    );

    expect(html).toContain("役職は未設定です");
    expect(html).not.toContain("アカウント");
  });
});
