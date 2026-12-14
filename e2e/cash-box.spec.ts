import { randomUUID } from "node:crypto";
import { test, expect } from "@playwright/test";
import { formatCurrency } from "../lib/format";
import { authPath, localUserClient } from "./support";

// Issue #267: 会計 records, edits and deletes cash-box counts on /cash-box; a
// member is denied. The ledger balance is read as of a date long before any E2E
// transaction (2000-01-15), so it is 0 and the difference equals the counted JPY
// total, whatever other specs have seeded into the cash wallet.

const COUNTED_ON = "2000-01-15";

// Notes created by this spec; counts carrying them are removed after every test.
const createdNotes: string[] = [];

test.afterEach(async () => {
  const notes = createdNotes.splice(0);
  if (notes.length === 0) return;
  // service_role has no grant on cash_counts, so clean up as the 会計 user (RLS allows it).
  const client = await localUserClient("accounting");
  const { error } = await client.from("cash_counts").delete().in("note", notes);
  if (error) throw error;
});

test.describe("accounting", () => {
  test.use({ storageState: authPath("accounting") });

  test("creates a count with JPY and one USD row, sees total and difference, edits, and deletes it", async ({ page }) => {
    const note = `E2E cash box ${randomUUID()}`;
    createdNotes.push(note);
    await page.goto("/cash-box");
    await expect(page.getByRole("heading", { name: "金庫の枚数", exact: true })).toBeVisible();

    // Create: 2 × 1万円札 + 3 × 500円玉 = 21,500 and 50 × USD 0.25 = USD 12.50.
    await page.getByRole("button", { name: "枚数を登録", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "金庫の枚数を登録" });
    await dialog.getByLabel("数えた日", { exact: true }).fill(COUNTED_ON);
    await dialog.getByLabel("1万円札", { exact: true }).fill("2");
    await dialog.getByLabel("500円玉", { exact: true }).fill("3");
    await expect(dialog.getByTestId("cash-form-jpy-total")).toContainText(formatCurrency(21_500));
    await dialog.getByRole("button", { name: "外貨の行を追加", exact: true }).click();
    await dialog.getByRole("combobox", { name: "通貨", exact: true }).click();
    await page.getByRole("option", { name: "USD 米ドル", exact: true }).click();
    await dialog.getByLabel("金種", { exact: true }).fill("0.25");
    await dialog.getByLabel("枚数", { exact: true }).fill("50");
    await dialog.getByLabel("備考（任意）", { exact: true }).fill(note);
    await dialog.getByRole("button", { name: "保存", exact: true }).click();
    await expect(dialog).toBeHidden();

    const card = page.getByTestId("cash-count-card").filter({ hasText: note });
    await expect(card).toHaveCount(1);
    await expect(card).toContainText(COUNTED_ON);
    await expect(card).toContainText(formatCurrency(21_500));
    await expect(card).toContainText(`台帳の金庫残高（${COUNTED_ON} 時点）`);
    await expect(card).toContainText(formatCurrency(0));
    await expect(card).toContainText(`実物が ${formatCurrency(21_500)} 多い`);
    // Foreign currency is grouped with its own total and stays out of the JPY total.
    await expect(card.getByTestId("cash-count-foreign-group")).toContainText("USD 12.50");

    // Edit: one 500円玉 instead of three (20,500 − 0 = 20,500).
    await card.getByRole("button", { name: /の記録を編集$/ }).click();
    const editDialog = page.getByRole("dialog", { name: "金庫の枚数を編集" });
    await editDialog.getByLabel("500円玉", { exact: true }).fill("1");
    await editDialog.getByRole("button", { name: "保存", exact: true }).click();
    await expect(editDialog).toBeHidden();
    await expect(card).toContainText(`実物が ${formatCurrency(20_500)} 多い`);

    // Both writes are in 変更履歴.
    await page.goto("/audit-logs?table=cash_counts");
    await expect(page.getByRole("list", { name: "変更履歴一覧" })).toContainText(COUNTED_ON);

    // Delete (with confirmation).
    await page.goto("/cash-box");
    await card.getByRole("button", { name: /の記録を削除$/ }).click();
    await page.getByRole("alertdialog").getByRole("button", { name: "削除する", exact: true }).click();
    await expect(page.getByRole("alertdialog")).toBeHidden();
    await expect(page.getByTestId("cash-count-card").filter({ hasText: note })).toHaveCount(0);
  });

  test("shows 金庫の枚数 in the sidebar", async ({ page }) => {
    await page.goto("/cash-box");
    await expect(page.getByRole("link", { name: "金庫の枚数", exact: true }).first()).toBeVisible();
  });
});

test.describe("ordinary member", () => {
  test.use({ storageState: authPath("memberA") });

  test("sees access denied, no sidebar entry, and no rows through the Data API", async ({ page }) => {
    await page.goto("/cash-box");
    await expect(page.getByRole("alert").filter({ hasText: "アクセス権限がありません" })).toBeVisible();
    await expect(page.getByRole("link", { name: "金庫の枚数", exact: true })).toHaveCount(0);

    const client = await localUserClient("memberA");
    const read = await client.from("cash_counts").select("id");
    expect(read.error).toBeNull();
    expect(read.data).toEqual([]);
    const write = await client.from("cash_counts").insert({ counted_on: COUNTED_ON });
    expect(write.error).not.toBeNull();
  });
});
