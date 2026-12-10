import { randomUUID } from "node:crypto";
import { test, expect } from "@playwright/test";
import type { Database } from "../lib/database.types";
import { authPath, groups, localAdmin, setupMetadata, transactionRow } from "./support";

// Issue #85: /applications and /subsidies filter on the server, across every row
// (not only the 50 on screen), and keep the conditions in the URL.
// The shared E2E database keeps rows from other tests, so every row here carries
// a unique token and no assertion depends on absolute counts.

const PAGE_SIZE = 50;
const FILLER_COUNT = PAGE_SIZE;

test.use({ storageState: authPath("memberA") });

// About 50 pending rows per test would otherwise stay in the shared database and
// break specs that count pending rows (approval-queue). Soft-delete them after each test.
const seededTransactionIds: string[] = [];
const seededSubsidyItemIds: string[] = [];

test.afterEach(async () => {
  const deletedAt = new Date().toISOString();
  const admin = localAdmin();
  const transactionIds = seededTransactionIds.splice(0);
  const subsidyItemIds = seededSubsidyItemIds.splice(0);
  if (transactionIds.length > 0) {
    const { error } = await admin.from("transactions").update({ deleted_at: deletedAt }).in("id", transactionIds);
    if (error) throw error;
  }
  if (subsidyItemIds.length > 0) {
    const { error } = await admin.from("subsidy_items").update({ deleted_at: deletedAt }).in("id", subsidyItemIds);
    if (error) throw error;
  }
});

// The target is inserted first (older created_at) and the fillers afterwards, so
// the default order (newest first) puts the target after the first 50 rows.
async function seedExpensesTargetLast(token: string): Promise<string> {
  const admin = localAdmin();
  const metadata = await setupMetadata();
  const base = {
    date: metadata.date,
    amount: -1234,
    accounting_group_id: groups.team.id,
    fiscal_year_id: metadata.fiscalYear,
    financial_account_id: metadata.financialAccountId,
    created_by: metadata.userIds.memberA,
    transaction_kind: "expense",
    approval_status: "pending" as const,
  };
  const target = `${token} target`;
  const firstId = randomUUID();
  const first = await admin.from("transactions").insert({ id: firstId, ...base, description: target });
  if (first.error) throw first.error;
  seededTransactionIds.push(firstId);
  const fillers = Array.from({ length: FILLER_COUNT }, (_, index) => ({
    id: randomUUID(),
    ...base,
    description: `${token} filler ${index}`,
  }));
  const rest = await admin.from("transactions").insert(fillers);
  if (rest.error) throw rest.error;
  seededTransactionIds.push(...fillers.map((filler) => filler.id));
  return target;
}

async function seedSubsidiesTargetLast(token: string): Promise<string> {
  const admin = localAdmin();
  const metadata = await setupMetadata();
  const row = (name: string, status: Database["public"]["Enums"]["subsidy_status"]) => ({
    id: randomUUID(),
    category: "activity" as const,
    term: 1,
    expense_type: "equipment" as const,
    accounting_group_id: groups.team.id,
    applicant_id: metadata.userIds.memberA,
    fiscal_year_id: metadata.fiscalYear,
    name,
    requested_amount: 3000,
    justification: "E2E list filters",
    status,
  });
  const target = `${token} target`;
  const firstRow = row(target, "accounting_received");
  const first = await admin.from("subsidy_items").insert(firstRow);
  if (first.error) throw first.error;
  seededSubsidyItemIds.push(firstRow.id);
  const fillers = Array.from({ length: FILLER_COUNT }, (_, index) => row(`${token} filler ${index}`, "pending"));
  const rest = await admin.from("subsidy_items").insert(fillers);
  if (rest.error) throw rest.error;
  seededSubsidyItemIds.push(...fillers.map((filler) => filler.id));
  return target;
}

test.describe("/applications", () => {
  test("a search finds a row beyond the first 50 and survives a reload", async ({ page }) => {
    const token = `E2E filter ${randomUUID()}`;
    const target = await seedExpensesTargetLast(token);

    await page.goto("/applications");
    // The default list shows the newest 50 rows, so the oldest row is not there.
    await expect(transactionRow(page, target)).toHaveCount(0);

    const search = page.getByLabel("概要", { exact: true });
    await search.fill(target);
    await expect(page).toHaveURL(/q=/);
    await expect(transactionRow(page, target)).toBeVisible();
    await expect(page.getByTestId("filter-result-count")).toContainText("1件 / 1件中");
    // The shared loading.tsx must not replace the bar during a searchParams-only navigation.
    await expect(search).toBeFocused();
    await expect(search).toHaveValue(target);

    await page.reload();
    await expect(page.getByLabel("概要", { exact: true })).toHaveValue(target);
    await expect(transactionRow(page, target)).toBeVisible();

    await page.getByRole("button", { name: "条件をクリア", exact: true }).click();
    await expect(page).not.toHaveURL(/q=/);
    await expect(page.getByLabel("概要", { exact: true })).toHaveValue("");
  });

  test("pagination keeps the filter and reaches the last match", async ({ page }) => {
    const token = `E2E filter ${randomUUID()}`;
    const target = await seedExpensesTargetLast(token);

    await page.goto(`/applications?q=${encodeURIComponent(token)}`);
    await expect(page.getByTestId("filter-result-count")).toContainText(`${PAGE_SIZE}件 / ${PAGE_SIZE + 1}件中`);
    await expect(transactionRow(page, target)).toHaveCount(0);

    await page.getByRole("link", { name: "次へ", exact: true }).click();
    await expect(page).toHaveURL(/page=1/);
    await expect(page).toHaveURL(/q=/);
    await expect(transactionRow(page, target)).toBeVisible();
    await expect(page.getByLabel("概要", { exact: true })).toHaveValue(token);

    // Changing a filter returns to the first page.
    await page.getByLabel("概要", { exact: true }).fill(`${token} filler 1`);
    await expect(page).not.toHaveURL(/page=1/);
    await expect(transactionRow(page, `${token} filler 1`).first()).toBeVisible();
  });

  test("a status filter with no match shows the empty message and can be cleared", async ({ page }) => {
    const token = `E2E filter ${randomUUID()}`;
    await seedExpensesTargetLast(token);

    await page.goto(`/applications?q=${encodeURIComponent(token)}&status=rejected`);
    await expect(page.getByText("条件に一致する申請がありません。", { exact: true })).toBeVisible();
    await expect(page.getByRole("combobox", { name: "状態", exact: true })).toContainText("却下");

    await page.getByRole("button", { name: "条件をクリア", exact: true }).click();
    // 「条件をクリア」 resets every filter, the search text included.
    await expect(page).not.toHaveURL(/[?&](status|q)=/);
    await expect(page.getByLabel("概要", { exact: true })).toHaveValue("");
    await expect(page.getByText("条件に一致する申請がありません。", { exact: true })).toHaveCount(0);
  });

  test("an invalid or hostile query falls back to the defaults", async ({ page }) => {
    await page.goto("/applications?status=bogus&income=%25&group=1&page=-3&sort=description&q=%25_%5C");
    await expect(page.getByRole("heading", { level: 1 })).toContainText("経費申請");
    await expect(page.getByRole("combobox", { name: "状態", exact: true })).toContainText("すべて");
    // The search text is a literal, so it matches nothing instead of everything.
    await expect(page.getByTestId("filter-result-count")).toContainText("0件 / 0件中");
  });
});

test.describe("/subsidies", () => {
  test("search and status filters find an item beyond the first 50", async ({ page }) => {
    const token = `E2E filter ${randomUUID()}`;
    const target = await seedSubsidiesTargetLast(token);

    await page.goto("/subsidies");
    await expect(page.getByRole("row").filter({ hasText: target })).toHaveCount(0);

    const search = page.getByLabel("項目名", { exact: true });
    await search.fill(token);
    await expect(page).toHaveURL(/q=/);
    await expect(page.getByTestId("filter-result-count")).toContainText(`${PAGE_SIZE}件 / ${PAGE_SIZE + 1}件中`);
    await expect(search).toBeFocused();

    await page.getByRole("combobox", { name: "状態", exact: true }).click();
    await page.getByRole("option", { name: "受付済", exact: true }).click();
    await expect(page).toHaveURL(/status=accounting_received/);
    await expect(page.getByRole("row").filter({ hasText: target })).toBeVisible();
    await expect(page.getByTestId("filter-result-count")).toContainText("1件 / 1件中");

    await page.reload();
    await expect(page.getByLabel("項目名", { exact: true })).toHaveValue(token);
    await expect(page.getByRole("combobox", { name: "状態", exact: true })).toContainText("受付済");
    await expect(page.getByRole("row").filter({ hasText: target })).toBeVisible();

    await page.getByRole("button", { name: "条件をクリア", exact: true }).click();
    await expect(page).not.toHaveURL(/status=|q=/);
  });

  test("pagination keeps the filter", async ({ page }) => {
    const token = `E2E filter ${randomUUID()}`;
    const target = await seedSubsidiesTargetLast(token);

    await page.goto(`/subsidies?q=${encodeURIComponent(token)}`);
    await expect(page.getByRole("row").filter({ hasText: target })).toHaveCount(0);

    await page.getByRole("link", { name: "次へ", exact: true }).click();
    await expect(page).toHaveURL(/page=1/);
    await expect(page).toHaveURL(/q=/);
    await expect(page.getByRole("row").filter({ hasText: target })).toBeVisible();
  });
});
