// @vitest-environment jsdom
import { createElement } from "react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";

let currentSearch = "";
vi.mock("next/navigation", () => ({
  useRouter: () => ({ replace: vi.fn(), push: vi.fn(), refresh: vi.fn() }),
  usePathname: () => "/members",
  useSearchParams: () => new URLSearchParams(currentSearch),
}));
vi.mock("@/app/(authenticated)/members/manage/actions", () => ({
  retireMember: vi.fn(),
  deleteMember: vi.fn(),
  resetPasswordMember: vi.fn(),
  addMember: vi.fn(),
  updateMember: vi.fn(),
}));

const { MembersTable } = await import("@/components/members-table");
const { ManageMembersClient } = await import(
  "@/app/(authenticated)/members/manage/_components/manage-members-client"
);

const MEMBERS = [
  { id: "1", name: "山田太郎", student_number: "1A001", grade: 2, roles: "部長" },
  { id: "2", name: "佐藤花子", student_number: "1A002", grade: 3, roles: "会計、部員" },
  { id: "3", name: "鈴木一郎", student_number: "9Z999", grade: 0, roles: "OB・OG" },
];

function setUrl(search: string) {
  currentSearch = search;
  window.history.replaceState(null, "", `/members${search ? `?${search}` : ""}`);
}

function bodyNames(): string[] {
  return screen
    .getAllByRole("row")
    .slice(1)
    .map((row) => within(row).getAllByRole("cell")[0].textContent ?? "");
}

beforeAll(() => {
  globalThis.ResizeObserver ??= class {
    observe() {}
    unobserve() {}
    disconnect() {}
  };
  Element.prototype.scrollIntoView ??= () => {};
  Element.prototype.hasPointerCapture ??= () => false;
  Element.prototype.releasePointerCapture ??= () => {};
});
beforeEach(() => setUrl(""));
afterEach(cleanup);

describe("/members filters", () => {
  it("shows every member and the total count without a filter", () => {
    render(createElement(MembersTable, { members: MEMBERS }));
    expect(bodyNames()).toEqual(["山田太郎", "佐藤花子", "鈴木一郎"]);
    expect(screen.getByTestId("filter-result-count").textContent).toBe("3件 / 3件中");
    expect(screen.queryByRole("button", { name: "条件をクリア" })).toBeNull();
  });

  it("applies the filters stored in the URL", () => {
    setUrl("q=花&grade=3&roles=会計&active=1");
    render(createElement(MembersTable, { members: MEMBERS }));
    expect(bodyNames()).toEqual(["佐藤花子"]);
    expect(screen.getByTestId("filter-result-count").textContent).toBe("1件 / 3件中");
    expect(screen.getByRole("button", { name: "条件をクリア" })).toBeTruthy();
  });

  it("sorts by the URL's sort and direction", () => {
    setUrl("sort=grade&dir=desc");
    render(createElement(MembersTable, { members: MEMBERS }));
    expect(bodyNames()).toEqual(["佐藤花子", "山田太郎", "鈴木一郎"]);
  });

  it("writes the debounced search text to the URL", () => {
    vi.useFakeTimers();
    try {
      render(createElement(MembersTable, { members: MEMBERS }));
      fireEvent.change(screen.getByLabelText("学籍番号"), { target: { value: "1A" } });
      act(() => {
        vi.advanceTimersByTime(300);
      });
      expect(window.location.search).toBe("?number=1A");
    } finally {
      vi.useRealTimers();
    }
  });

  it("clears every condition from the URL but keeps unrelated params", () => {
    setUrl("q=山&grade=2&year=2026");
    render(createElement(MembersTable, { members: MEMBERS }));
    fireEvent.click(screen.getByRole("button", { name: "条件をクリア" }));
    expect(window.location.search).toBe("?year=2026");
  });

  it("starts the sort from the header buttons", () => {
    render(createElement(MembersTable, { members: MEMBERS }));
    fireEvent.click(screen.getByRole("button", { name: "学年" }));
    expect(window.location.search).toBe("?sort=grade");
  });

  it("shows the empty state when nothing matches", () => {
    setUrl("q=存在しない");
    render(createElement(MembersTable, { members: MEMBERS }));
    expect(screen.getByText("該当する部員が見つかりません")).toBeTruthy();
  });
});

describe("/members/manage filters", () => {
  const MANAGE_MEMBERS = [
    { id: "1", name: "山田太郎", student_number: "1A001", grade: 2, role_names: ["部長"], role_ids: ["r1"] },
    { id: "2", name: "佐藤花子", student_number: "1A002", grade: 3, role_names: ["会計"], role_ids: ["r2"] },
    { id: "3", name: "鈴木一郎", student_number: "9Z999", grade: 0, role_names: ["OB・OG"], role_ids: ["r3"] },
  ];
  const ROLES = [
    { id: "r1", name: "部長" },
    { id: "r2", name: "会計" },
    { id: "r3", name: "OB・OG" },
  ];

  it("filters with the same URL contract as the member list and keeps the add button", () => {
    setUrl("number=1A&roles=部長");
    render(createElement(ManageMembersClient, { members: MANAGE_MEMBERS, allRoles: ROLES }));
    expect(bodyNames()).toEqual(["山田太郎"]);
    expect(screen.getByTestId("filter-result-count").textContent).toBe("1件 / 3件中");
    const addButton = screen.getByRole("button", { name: /部員を追加/ });
    expect(addButton).toBeTruthy();
    // the add button sits beside the filter group, not inside it
    const group = screen.getByRole("group", { name: "絞り込み" });
    expect(group.contains(addButton)).toBe(false);
  });
});
