import { test, expect } from "@playwright/test";
import { authPath, localAdmin, seedSubsidyItem, setupMetadata, uniqueDescription } from "./support";

test.describe("subsidy status RPC workflow", () => {
  test.use({ storageState: authPath("accounting") });

  test("previews allow and warn changes, blocks invalid rejection, and rejects a stale preview", async ({ page }) => {
    const itemName = uniqueDescription("status flow");
    const itemId = await seedSubsidyItem(itemName, "accounting_received");
    await page.goto("/subsidies/manage");

    const row = page.getByRole("row").filter({ hasText: itemName });
    await expect(row).toBeVisible();
    await row.getByRole("combobox").click();
    await page.getByRole("option", { name: "申請中", exact: true }).click();
    let dialog = page.getByRole("dialog", { name: new RegExp(itemName) });
    await expect(dialog.getByText("受付済 → 申請中", { exact: false })).toBeVisible();
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("確認結果: 変更可能", { exact: true })).toBeVisible();
    await expect(dialog.getByText("取引は変更・削除されず、そのまま残ります。", { exact: true })).toBeVisible();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeEnabled();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(row).toContainText("申請中");

    // Returning to a prior state is a warning transition that needs a reason
    // and a fresh preview after the reason changes.
    await row.getByRole("combobox").click();
    await page.getByRole("option", { name: "受付済", exact: true }).click();
    dialog = page.getByRole("dialog", { name: new RegExp(itemName) });
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("確認結果: 確認が必要", { exact: true })).toBeVisible();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await dialog.getByLabel("変更理由（必須）").fill("申請書類を差し替えて再確認するため");
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeEnabled();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(row).toContainText("受付済");

    // A stale preview is not replayed: a concurrent metadata edit increments
    // the same row version, so execution must ask the user to start over.
    await row.getByRole("combobox").click();
    await page.getByRole("option", { name: "申請中", exact: true }).click();
    dialog = page.getByRole("dialog", { name: new RegExp(itemName) });
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeEnabled();
    const { error } = await localAdmin().from("subsidy_items")
      .update({ remarks: "concurrent metadata edit" }).eq("id", itemId);
    expect(error).toBeNull();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(page.getByRole("dialog")).toHaveCount(0);
    await expect(page.getByText("申請が更新されています。再読み込みして、あらためて状況変更を確認してください", { exact: true })).toBeVisible();

    // A→R is legal, so use a separate I row to verify the forbidden target is
    // removed from the selector and the explanation stays visible.
    const invalidName = uniqueDescription("invalid rejection");
    await seedSubsidyItem(invalidName, "application_in_progress");
    await page.reload();
    const invalidRow = page.getByRole("row").filter({ hasText: invalidName });
    await expect(invalidRow).toBeVisible();
    await invalidRow.getByRole("combobox").click();
    await expect(page.getByRole("option", { name: "却下（変更不可）", exact: true })).toBeDisabled();

    // The E2E setup metadata remains a current local-only fixture.
    expect((await setupMetadata()).fiscalYear).toBeGreaterThan(2000);
  });

  test("discards a dry-run response when its input changes while the request is pending", async ({ page }) => {
    const itemName = uniqueDescription("status pending preview");
    await seedSubsidyItem(itemName, "accounting_received");
    await page.goto("/subsidies/manage");

    const row = page.getByRole("row").filter({ hasText: itemName });
    await expect(row).toBeVisible();
    await row.getByRole("combobox").click();
    await page.getByRole("option", { name: "申請中", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: new RegExp(itemName) });
    const reason = dialog.getByLabel("変更理由");
    await reason.fill("確認要求時点の理由");

    let releaseRequest!: () => void;
    let markRequestPaused!: () => void;
    const requestPaused = new Promise<void>((resolve) => { markRequestPaused = resolve; });
    const continueRequest = new Promise<void>((resolve) => { releaseRequest = resolve; });
    let pauseNextAction = true;
    await page.route("**/subsidies/manage**", async (route) => {
      const request = route.request();
      if (pauseNextAction && request.method() === "POST" && request.headers()["next-action"]) {
        pauseNextAction = false;
        markRequestPaused();
        await continueRequest;
      }
      await route.continue();
    });

    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await requestPaused;
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await reason.fill("確認要求中に変更した理由");
    releaseRequest();

    await expect(dialog.getByText("確認結果: 変更可能", { exact: true })).toHaveCount(0);
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("確認結果: 変更可能", { exact: true })).toBeVisible();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(row).toContainText("申請中");
  });

  test("refreshes after a version conflict returned by dry-run", async ({ page }) => {
    const itemName = uniqueDescription("status dry-run conflict");
    const itemId = await seedSubsidyItem(itemName, "accounting_received");
    await page.goto("/subsidies/manage");

    const row = page.getByRole("row").filter({ hasText: itemName });
    await expect(row).toBeVisible();
    await row.getByRole("combobox").click();
    await page.getByRole("option", { name: "申請中", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: new RegExp(itemName) });

    const { error } = await localAdmin().from("subsidy_items")
      .update({ remarks: "concurrent edit before dry-run" }).eq("id", itemId);
    expect(error).toBeNull();

    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(page.getByRole("dialog")).toHaveCount(0);
    await expect(page.getByText("申請が更新されています。再読み込みして、あらためて状況変更を確認してください", { exact: true })).toBeVisible();
  });
});
