// Responsive smoke test: every screen is opened on the desktop, tablet and
// mobile projects (see playwright.config.ts) and must load, fit its viewport
// horizontally, and expose navigation. A full-page screenshot per screen is
// attached to the HTML report for human review.
//
// Possible follow-up: pixel-diff baselines with `toHaveScreenshot`. They are
// intentionally not used here because OS-level font rendering differs between
// developer machines and CI runners, which makes baselines flaky.
import { test, expect, type Locator, type Page, type TestInfo } from "./test";
import { authPath, groups, openLedger, seedExpense, type UserRole, uniqueDescription } from "./support";

// Tailwind `md`: at or above this width the sidebar is shown, below it the
// hamburger menu and bottom navigation take over.
const MD_BREAKPOINT_PX = 768;
// Tolerates sub-pixel rounding of scroll and inner widths.
const OVERFLOW_TOLERANCE_PX = 1;
// Tailwind `xl`: at or above this width the home approval queue is a table;
// below it, a card list.
const QUEUE_TABLE_BREAKPOINT_PX = 1280;

type Screen = {
  path: string;
  slug: string;
  heading: string | RegExp;
};

// The ledger title is "<group>の出納帳" once a group is selected.
const memberScreens: Screen[] = [
  { path: "/", slug: "home", heading: "ホーム" },
  { path: "/applications", slug: "applications", heading: "経費申請" },
  { path: "/subsidies", slug: "subsidies", heading: "支援金申請" },
  { path: "/ledger", slug: "ledger", heading: /出納帳$/ },
  { path: "/members", slug: "members", heading: "部員情報一覧" },
  { path: "/settings", slug: "settings", heading: "設定" },
];

const adminOnlyScreens: Screen[] = [
  { path: "/subsidies/manage", slug: "subsidies-manage", heading: "支援金管理" },
  { path: "/members/manage", slug: "members-manage", heading: "部員管理" },
  { path: "/budget", slug: "budget", heading: "予算管理" },
  { path: "/audit-logs", slug: "audit-logs", heading: "変更履歴" },
];

// Links every role sees, plus one link only the admin sees.
const commonNavLinks = ["ホーム", "経費申請", "設定"];
const adminNavLinks = [...commonNavLinks, "部員管理"];

type Overflow = { documentOverflow: number; mainOverflow: number };

function usesSidebar(page: Page): boolean {
  const viewport = page.viewportSize();
  if (!viewport) throw new Error("Responsive tests need a fixed viewport");
  return viewport.width >= MD_BREAKPOINT_PX;
}

// The authenticated layout clips the document (`h-screen` + `overflow-hidden`)
// and scrolls inside <main>, so the page itself and <main> are both measured.
// Inner scroll containers such as tables are allowed to scroll on their own.
async function measureOverflow(page: Page): Promise<Overflow> {
  return page.evaluate(() => {
    const root = document.documentElement;
    const main = document.querySelector("main");
    return {
      documentOverflow: root.scrollWidth - window.innerWidth,
      mainOverflow: main ? main.scrollWidth - main.clientWidth : 0,
    };
  });
}

async function expectNoHorizontalOverflow(page: Page): Promise<void> {
  const { documentOverflow, mainOverflow } = await measureOverflow(page);
  expect(documentOverflow, "document scrollWidth exceeds the viewport").toBeLessThanOrEqual(
    OVERFLOW_TOLERANCE_PX,
  );
  expect(mainOverflow, "<main> scrollWidth exceeds its own width").toBeLessThanOrEqual(
    OVERFLOW_TOLERANCE_PX,
  );
}

async function attachScreenshot(page: Page, testInfo: TestInfo, name: string): Promise<void> {
  await page.evaluate(() => document.fonts.ready);
  await testInfo.attach(`${testInfo.project.name}-${name}.png`, {
    body: await page.screenshot({ fullPage: true }),
    contentType: "image/png",
  });
}

async function expectLinksVisible(scope: Locator, labels: string[]): Promise<void> {
  for (const label of labels) {
    await expect(scope.getByRole("link", { name: label, exact: true })).toBeVisible();
  }
}

async function expectNavigationReachable(page: Page, labels: string[]): Promise<void> {
  if (usesSidebar(page)) {
    await expectLinksVisible(page.locator("aside"), labels);
    return;
  }
  // Table rows can also have a "メニューを開く" button; the layout's hamburger
  // is rendered after the page content, so it is the last match.
  await page.getByRole("button", { name: "メニューを開く", exact: true }).last().click();
  const drawer = page.getByRole("dialog", { name: "無線研会計班" });
  await expect(drawer).toBeVisible();
  await expectLinksVisible(drawer, labels);
}

function defineScreenTests(role: UserRole, screens: Screen[], navLinks: string[]): void {
  const suffix = role === "admin" ? "" : "-member";
  for (const screen of screens) {
    test(`${screen.path} fits the viewport and has reachable navigation`, async ({ page }, testInfo) => {
      const response = await page.goto(screen.path);
      expect(response?.ok()).toBe(true);
      await expect(page.getByRole("heading", { level: 1, name: screen.heading })).toBeVisible();

      await expectNoHorizontalOverflow(page);
      await attachScreenshot(page, testInfo, `${screen.slug}${suffix}`);
      await expectNavigationReachable(page, navLinks);
    });
  }
}

test.describe("login (unauthenticated)", () => {
  test("/login fits the viewport", async ({ page }, testInfo) => {
    const response = await page.goto("/login");
    expect(response?.ok()).toBe(true);
    await expect(page.getByLabel("学籍番号（7桁）")).toBeVisible();
    await expect(page.getByRole("button", { name: "ログイン", exact: true })).toBeVisible();

    await expectNoHorizontalOverflow(page);
    await attachScreenshot(page, testInfo, "login");
  });

  // The next/font variables must be defined where Tailwind resolves
  // --font-sans (<html>); otherwise the page silently uses the system stack.
  test("text uses Geist with Noto Sans JP for Japanese", async ({ page }) => {
    await page.goto("/login");
    const family = await page.evaluate(() => getComputedStyle(document.body).fontFamily);
    expect(family).toMatch(/^Geist\b/);
    expect(family).toContain("Noto Sans JP");
  });
});

test.describe("admin", () => {
  test.use({ storageState: authPath("admin") });
  defineScreenTests("admin", [...memberScreens, ...adminOnlyScreens], adminNavLinks);
});

test.describe("member", () => {
  test.use({ storageState: authPath("memberA") });
  defineScreenTests("memberA", memberScreens, commonNavLinks);
});

test.describe("applicant wallet selector visibility", () => {
  test.use({ storageState: authPath("memberA") });

  test("applicant new transaction form has no wallet selector", async ({ page }) => {
    await page.goto("/applications");
    await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
    const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
    await expect(dialog.getByRole("combobox", { name: "財布", exact: true })).toHaveCount(0);
  });
});

test.describe("mobile wallet selector", () => {
  test.use({ storageState: authPath("accounting") });

  test("wallet selector works in the mobile new-transaction FAB", async ({ page }) => {
    if ((page.viewportSize()?.width ?? MD_BREAKPOINT_PX) >= MD_BREAKPOINT_PX) test.skip();
    await page.goto("/");
    await page.getByRole("button", { name: "新規申請", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
    const wallet = dialog.getByRole("combobox", { name: "財布", exact: true });
    await expect(wallet).toBeVisible();
    await wallet.click();
    await page.getByRole("option", { name: "銀行口座", exact: true }).click();
    await expect(wallet).toContainText("銀行口座");
  });

  test("mobile approval can choose a wallet", async ({ page }) => {
    if ((page.viewportSize()?.width ?? MD_BREAKPOINT_PX) >= MD_BREAKPOINT_PX) test.skip();
    const description = uniqueDescription("responsive mobile approval wallet");
    await seedExpense("memberA", description, groups.team.id);
    await openLedger(page, groups.team.name);
    const card = page.locator("div.border.rounded-lg").filter({ hasText: description }).first();
    await expect(card).toBeVisible();
    await card.getByRole("button", { name: "承認する", exact: true }).click();
    const dialog = page.getByRole("alertdialog");
    const wallet = dialog.getByRole("combobox", { name: "財布", exact: true });
    await expect(wallet).toBeVisible();
    await wallet.click();
    await page.getByRole("option", { name: "銀行口座", exact: true }).click();
    await expect(wallet).toContainText("銀行口座");
    await dialog.getByRole("button", { name: "キャンセル", exact: true }).click();
  });

  test("home approval queue shows cards below the desktop table breakpoint", async ({ page }) => {
    if ((page.viewportSize()?.width ?? QUEUE_TABLE_BREAKPOINT_PX) >= QUEUE_TABLE_BREAKPOINT_PX) test.skip();
    const description = uniqueDescription("responsive queue card");
    await seedExpense("memberB", description, groups.team.id);
    await page.goto("/");
    const queue = page.getByRole("region", { name: "承認待ちの申請" });
    const card = queue.locator("div.border.rounded-lg").filter({ hasText: description }).filter({ visible: true });
    await expect(card).toBeVisible();
    await expect(queue.getByRole("table")).toBeHidden();
    await card.getByRole("button", { name: "承認する", exact: true }).click();
    const wallet = page.getByRole("alertdialog").getByRole("combobox", { name: "財布", exact: true });
    await expect(wallet).toBeVisible();
    await page.getByRole("alertdialog").getByRole("button", { name: "キャンセル", exact: true }).click();
  });
});
