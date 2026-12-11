import { randomUUID } from "node:crypto";
import { test, expect } from "@playwright/test";
import { formatCurrency } from "../lib/format";
import { authPath, localAdmin, setupMetadata, uniqueDescription } from "./support";

// Issue #74: 会計 edits a budget from /budget. The spec owns a throwaway group and
// its budget row, so it never edits E2E Team / E2E Open budgets that other specs
// read. The group has no deleted_at column; it is deactivated afterwards, which
// removes it from the budget table and every group selector.

const INITIAL_AMOUNT = 100_000;
const INITIAL_CARRYOVER = 5_000;
const NEW_AMOUNT = 234_500;
const NEW_CARRYOVER = 12_300;

test.use({ storageState: authPath("accounting") });

// Groups created by this spec; deactivated after every test.
const createdGroupIds: string[] = [];

test.afterEach(async () => {
  const groupIds = createdGroupIds.splice(0);
  if (groupIds.length === 0) return;
  const { error } = await localAdmin().from("accounting_groups").update({ is_active: false }).in("id", groupIds);
  if (error) throw error;
});

async function seedGroupWithBudget(name: string): Promise<{ groupId: string; fiscalYear: number }> {
  const admin = localAdmin();
  const { fiscalYear } = await setupMetadata();
  const groupId = randomUUID();
  const group = await admin.from("accounting_groups").insert({ id: groupId, name, type: "general", is_active: true });
  if (group.error) throw group.error;
  createdGroupIds.push(groupId);
  const budget = await admin.from("budgets").insert({
    accounting_group_id: groupId,
    fiscal_year_id: fiscalYear,
    amount: INITIAL_AMOUNT,
    carryover_amount: INITIAL_CARRYOVER,
  });
  if (budget.error) throw budget.error;
  return { groupId, fiscalYear };
}

test("accounting updates the budget amount and carryover of a group in the current year", async ({ page }) => {
  const name = uniqueDescription("Budget group");
  const { groupId, fiscalYear } = await seedGroupWithBudget(name);
  const admin = localAdmin();

  await page.goto("/budget");
  const row = page.getByRole("row").filter({ hasText: name });
  await expect(row).toContainText(formatCurrency(INITIAL_AMOUNT));

  await page.getByRole("button", { name: "予算額を更新", exact: true }).click();
  const dialog = page.getByRole("dialog", { name: "予算額の更新" });
  await dialog.getByRole("combobox", { name: "会計区分", exact: true }).click();
  await page.getByRole("option", { name, exact: true }).click();
  // Selecting the group pre-fills the stored values.
  await expect(dialog.getByLabel("新しい予算額（円）", { exact: true })).toHaveValue(String(INITIAL_AMOUNT));
  await expect(dialog.getByLabel("前年度繰入金（円）", { exact: true })).toHaveValue(String(INITIAL_CARRYOVER));
  await dialog.getByLabel("新しい予算額（円）", { exact: true }).fill(String(NEW_AMOUNT));
  await dialog.getByLabel("前年度繰入金（円）", { exact: true }).fill(String(NEW_CARRYOVER));
  await dialog.getByRole("button", { name: "保存", exact: true }).click();
  await expect(dialog).toBeHidden();

  // The table shows the new values after the refresh, and so does a reload.
  await expect(row).toContainText(formatCurrency(NEW_AMOUNT));
  await expect(row).toContainText(formatCurrency(NEW_CARRYOVER));
  await page.reload();
  await expect(row).toContainText(formatCurrency(NEW_AMOUNT));

  const { data, error } = await admin.from("budgets")
    .select("amount, carryover_amount")
    .eq("accounting_group_id", groupId).eq("fiscal_year_id", fiscalYear);
  if (error) throw error;
  expect(data).toEqual([{ amount: NEW_AMOUNT, carryover_amount: NEW_CARRYOVER }]);
});

test("a negative amount is rejected in the dialog and leaves the stored budget unchanged", async ({ page }) => {
  const name = uniqueDescription("Budget group invalid");
  const { groupId, fiscalYear } = await seedGroupWithBudget(name);

  await page.goto("/budget");
  await page.getByRole("button", { name: "予算額を更新", exact: true }).click();
  const dialog = page.getByRole("dialog", { name: "予算額の更新" });
  await dialog.getByRole("combobox", { name: "会計区分", exact: true }).click();
  await page.getByRole("option", { name, exact: true }).click();
  await dialog.getByLabel("新しい予算額（円）", { exact: true }).fill("-1");
  await dialog.getByRole("button", { name: "保存", exact: true }).click();
  await expect(dialog.getByText("有効な金額を入力してください", { exact: true })).toBeVisible();
  await expect(dialog).toBeVisible();

  const { data, error } = await localAdmin().from("budgets")
    .select("amount, carryover_amount")
    .eq("accounting_group_id", groupId).eq("fiscal_year_id", fiscalYear);
  if (error) throw error;
  expect(data).toEqual([{ amount: INITIAL_AMOUNT, carryover_amount: INITIAL_CARRYOVER }]);
});
