import { test, expect, type Page } from "@playwright/test";
import {
  authPath,
  groups,
  seedExpense,
  seedSubsidyItem,
  setupMetadata,
  transactionRow,
  uniqueDescription,
} from "./support";

// Issue #85: /ledger and /subsidies/manage keep their filters in the URL, the
// ledger can be opened on a group with ?group=, and the home queue links to it.
// The local DB keeps leftover rows, so every check uses unique descriptions and
// never assumes an absolute count.

const ledgerHeading = (page: Page) => page.getByRole("heading", { level: 1 });
const groupSelect = (page: Page) =>
  page.getByRole("combobox", { name: "会計グループ", exact: true });

test.describe("admin ledger filters", () => {
  test.use({ storageState: authPath("admin") });

  test("opens the group from ?group= and updates the URL when the group changes", async ({ page }) => {
    await page.goto(`/ledger?group=${groups.open.id}`);
    await expect(ledgerHeading(page)).toContainText(groups.open.name);
    await expect(groupSelect(page)).toContainText(groups.open.name);

    await groupSelect(page).click();
    await page.getByRole("option", { name: groups.team.name, exact: true }).click();
    await expect(ledgerHeading(page)).toContainText(groups.team.name);
    await expect(page).toHaveURL(new RegExp(`group=${groups.team.id}`));

    await page.reload();
    await expect(ledgerHeading(page)).toContainText(groups.team.name);
    await expect(groupSelect(page)).toContainText(groups.team.name);
  });

  for (const [label, group] of [
    ["an unknown id", "00000000-0000-4000-8000-0000000000ff"],
    ["a malformed id", "not-a-group'; --"],
    ["an empty id", ""],
  ] as const) {
    test(`falls back to the default group for ${label}`, async ({ page }) => {
      await page.goto(`/ledger?group=${encodeURIComponent(group)}`);
      await expect(ledgerHeading(page)).toContainText(/の出納帳$/);
      await expect(page.getByText("取引一覧", { exact: true })).toBeVisible();
      await expect(page.getByText("出納帳データを読み込めませんでした")).toHaveCount(0);
      // The unusable value is replaced by the group actually shown.
      if (group !== "") await expect(page).not.toHaveURL(/group=not-a-group|group=0{8}-/);
    });
  }

  test("keeps the search, the status and the group in the URL across a reload, and clears them", async ({ page }) => {
    const mine = uniqueDescription("ledger filter mine");
    const other = uniqueDescription("ledger filter other");
    await seedExpense("memberB", mine, groups.team.id);
    await seedExpense("memberA", other, groups.team.id);

    await page.goto(`/ledger?group=${groups.team.id}`);
    await expect(transactionRow(page, mine)).toBeVisible();
    await expect(transactionRow(page, other)).toBeVisible();

    await page.getByLabel("検索", { exact: true }).fill(mine);
    await expect(page).toHaveURL(/q=/);
    await expect(transactionRow(page, mine)).toBeVisible();
    await expect(transactionRow(page, other)).toHaveCount(0);

    await page.getByRole("combobox", { name: "状態", exact: true }).click();
    await page.getByRole("option", { name: "受付中", exact: true }).click();
    await expect(page).toHaveURL(/status=pending/);

    await page.reload();
    await expect(page.getByLabel("検索", { exact: true })).toHaveValue(mine);
    await expect(page.getByRole("combobox", { name: "状態", exact: true })).toContainText("受付中");
    await expect(ledgerHeading(page)).toContainText(groups.team.name);
    await expect(transactionRow(page, mine)).toBeVisible();
    await expect(transactionRow(page, other)).toHaveCount(0);

    await page.getByRole("button", { name: "条件をクリア", exact: true }).click();
    await expect(page).not.toHaveURL(/q=|status=/);
    await expect(page).toHaveURL(new RegExp(`group=${groups.team.id}`));
    await expect(page.getByLabel("検索", { exact: true })).toHaveValue("");
    await expect(transactionRow(page, other)).toBeVisible();
  });

  test("keeps the filter when the fiscal year is changed", async ({ page }) => {
    const metadata = await setupMetadata();
    await page.goto(`/ledger?group=${groups.team.id}&q=zzz-nothing&year=${metadata.fiscalYear}`);
    await expect(page.getByLabel("検索", { exact: true })).toHaveValue("zzz-nothing");
    await page.getByRole("combobox", { name: "年度", exact: true }).click();
    const options = page.getByRole("option");
    const other = options.filter({ hasNotText: `${metadata.fiscalYear}年度` }).first();
    if ((await other.count()) === 0) test.skip(true, "only one fiscal year exists");
    await other.click();
    await expect(page).toHaveURL(/q=zzz-nothing/);
    await expect(page).toHaveURL(/year=/);
    await expect(ledgerHeading(page)).toContainText(/の出納帳$/);
    await expect(page.getByLabel("検索", { exact: true })).toHaveValue("zzz-nothing");
  });
});

test.describe("accounting: home queue deep links", () => {
  test.use({ storageState: authPath("accounting") });

  test("the group name in the queue opens that group's ledger in the row's year", async ({ page }) => {
    const description = uniqueDescription("queue deep link");
    await seedExpense("memberB", description, groups.open.id);
    const metadata = await setupMetadata();

    await page.goto("/");
    const queue = page.getByRole("region", { name: "承認待ちの申請" });
    const row = queue.getByRole("row").filter({ hasText: description });
    await expect(row).toBeVisible();
    await row.getByRole("link", { name: groups.open.name, exact: true }).click();

    await expect(page).toHaveURL(
      new RegExp(`/ledger\\?group=${groups.open.id}&year=${metadata.fiscalYear}$`),
    );
    await expect(ledgerHeading(page)).toContainText(groups.open.name);
    await expect(transactionRow(page, description)).toBeVisible();
  });
});

test.describe("admin subsidy management filters", () => {
  test.use({ storageState: authPath("admin") });

  test("keeps the search and the status in the URL across a reload, and clears them", async ({ page }) => {
    const mine = uniqueDescription("manage filter mine");
    const other = uniqueDescription("manage filter other");
    await seedSubsidyItem(mine, "pending");
    await seedSubsidyItem(other, "approved");

    await page.goto("/subsidies/manage");
    await expect(page.getByRole("row").filter({ hasText: mine })).toBeVisible();
    await expect(page.getByRole("row").filter({ hasText: other })).toBeVisible();

    await page.getByLabel("検索", { exact: true }).fill("manage filter");
    await page.getByRole("combobox", { name: "状況", exact: true }).click();
    await page.getByRole("option", { name: "申請中", exact: true }).click();
    await expect(page).toHaveURL(/status=pending/);
    await expect(page).toHaveURL(/q=manage/);

    await page.reload();
    await expect(page.getByLabel("検索", { exact: true })).toHaveValue("manage filter");
    await expect(page.getByRole("combobox", { name: "状況", exact: true })).toContainText("申請中");
    await expect(page.getByRole("row").filter({ hasText: mine })).toBeVisible();
    await expect(page.getByRole("row").filter({ hasText: other })).toHaveCount(0);

    await page.getByRole("button", { name: "条件をクリア", exact: true }).click();
    await expect(page).not.toHaveURL(/q=|status=/);
    await expect(page.getByRole("row").filter({ hasText: other })).toBeVisible();
  });

  test("opens with a status given in the URL", async ({ page }) => {
    const mine = uniqueDescription("manage url status");
    const other = uniqueDescription("manage url other");
    await seedSubsidyItem(mine, "pending");
    await seedSubsidyItem(other, "approved");

    await page.goto(`/subsidies/manage?status=pending&q=${encodeURIComponent("manage url")}`);
    await expect(page.getByRole("row").filter({ hasText: mine })).toBeVisible();
    await expect(page.getByRole("row").filter({ hasText: other })).toHaveCount(0);
  });

  test("falls back to every row for an invalid status", async ({ page }) => {
    const mine = uniqueDescription("manage bad status");
    await seedSubsidyItem(mine, "approved");
    await page.goto(`/subsidies/manage?status=bogus&q=${encodeURIComponent("manage bad status")}`);
    await expect(page.getByRole("row").filter({ hasText: mine })).toBeVisible();
  });
});
