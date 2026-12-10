import { test, expect } from "@playwright/test";
import { authPath, users } from "./support";

// Issue #85: filter state lives in the URL, survives a reload and can be cleared.
test.use({ storageState: authPath("admin") });

for (const path of ["/members", "/members/manage"]) {
  test(`${path} keeps member filters in the URL across a reload`, async ({ page }) => {
    const { studentNumber } = users.memberA;
    await page.goto(path);

    await page.getByLabel("学籍番号", { exact: true }).fill(studentNumber);
    await expect(page).toHaveURL(new RegExp(`number=${studentNumber}`));
    await expect(page.getByRole("row").filter({ hasText: studentNumber })).toHaveCount(1);

    await page.reload();
    await expect(page.getByLabel("学籍番号", { exact: true })).toHaveValue(studentNumber);
    await expect(page.getByRole("row").filter({ hasText: studentNumber })).toHaveCount(1);
    await expect(page.getByRole("row").filter({ hasText: users.memberB.studentNumber })).toHaveCount(0);

    await page.getByRole("button", { name: "条件をクリア", exact: true }).click();
    await expect(page).not.toHaveURL(/number=/);
    await expect(page.getByLabel("学籍番号", { exact: true })).toHaveValue("");
    await expect(page.getByRole("row").filter({ hasText: users.memberB.studentNumber })).toHaveCount(1);
  });
}

test("/audit-logs keeps the explicit submit button and puts the conditions in the URL", async ({ page }) => {
  await page.goto("/audit-logs");

  await page.getByLabel("操作", { exact: true }).selectOption("INSERT");
  // Nothing is applied until the button is pressed.
  await expect(page).not.toHaveURL(/action=INSERT/);
  await page.getByRole("button", { name: "絞り込む", exact: true }).click();
  await expect(page).toHaveURL(/action=INSERT/);

  await page.reload();
  await expect(page.getByLabel("操作", { exact: true })).toHaveValue("INSERT");

  await page.getByRole("link", { name: "リセット", exact: true }).click();
  await expect(page).not.toHaveURL(/action=/);
  await expect(page.getByLabel("操作", { exact: true })).toHaveValue("");
});
