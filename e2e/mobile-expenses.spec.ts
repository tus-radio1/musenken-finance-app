import path from "node:path";
import { test, expect, type Locator, type Page } from "@playwright/test";
import { authPath, groups, localAdmin, setupMetadata, uniqueDescription } from "./support";

// Issue #74: expense submission with a receipt at phone width. playwright.config.ts
// runs this spec only in the "mobile" project (Pixel 7, 412px), where /applications
// renders cards instead of the table and the form is the md:hidden entry. The desktop
// flow with the same receipts is covered by expenses.spec.ts.

const MD_BREAKPOINT_PX = 768;
const RECEIPT_FILES = ["receipt.png", "receipt.pdf"] as const;

// memberB uploads no receipts in other specs; memberA already uses part of its
// per-user upload limit (10/hour) in expenses, receipt-direct-upload and subsidy-purchase.
test.use({ storageState: authPath("memberB") });

// Descriptions submitted through the UI; their rows are soft-deleted after every test.
const submittedDescriptions: string[] = [];

test.afterEach(async () => {
  const descriptions = submittedDescriptions.splice(0);
  if (descriptions.length === 0) return;
  const metadata = await setupMetadata();
  const { error } = await localAdmin().from("transactions")
    .update({ deleted_at: new Date().toISOString() })
    .in("description", descriptions)
    .eq("created_by", metadata.userIds.memberB)
    .is("deleted_at", null);
  if (error) throw error;
});

function applicationCard(container: Page | Locator, description: string): Locator {
  return container.locator("div.border.rounded-lg").filter({ hasText: description }).filter({ visible: true });
}

for (const filename of RECEIPT_FILES) {
  test(`member submits an expense with ${filename} on a phone and opens its signed receipt`, async ({ page }) => {
    expect(page.viewportSize()?.width ?? MD_BREAKPOINT_PX).toBeLessThan(MD_BREAKPOINT_PX);
    const description = uniqueDescription(`mobile ${filename}`);
    submittedDescriptions.push(description);
    const metadata = await setupMetadata();

    await page.goto("/applications");
    // Only the md:hidden entry is visible at phone width.
    await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
    const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
    await dialog.getByLabel("日付", { exact: true }).fill(metadata.date.replaceAll("-", "/"));
    await dialog.getByLabel("金額 (円)", { exact: true }).fill("1234");
    await dialog.getByRole("combobox", { name: "会計グループ", exact: true }).click();
    await page.getByRole("option", { name: groups.team.name, exact: true }).click();
    await dialog.getByLabel("概要", { exact: true }).fill(description);
    // The dropzone exposes its hidden file input through aria-labelledby; clicking
    // the dropzone would open the native picker, which a phone-sized run must avoid.
    const receiptInput = dialog.getByLabel("領収書データ (任意)", { exact: true })
      .and(dialog.locator('input[type="file"]'));
    await expect(receiptInput).toHaveCount(1);
    await receiptInput.setInputFiles(path.resolve("e2e/fixtures", filename));
    await expect(dialog.getByText(filename, { exact: false })).toBeVisible();
    await dialog.getByRole("button", { name: "登録する", exact: true }).click();
    await expect(dialog).toBeHidden();

    // Find the card by its unique text through the search URL, not by list position.
    await page.goto(`/applications?q=${encodeURIComponent(description)}`);
    const card = applicationCard(page, description);
    await expect(card).toHaveCount(1);
    await expect(card).toContainText("受付中");
    await expect(card).toContainText(groups.team.name);

    await card.getByRole("button", { name: "詳細", exact: true }).click();
    const link = card.getByRole("link", { name: "表示", exact: true });
    await expect(link).toBeVisible();
    const href = await link.getAttribute("href");
    expect(href).toMatch(/^\/api\/receipts\?path=/);
    // Use this browser's cookies, inspect the actual 302, then fetch its target.
    const response = await page.request.get(href!, { maxRedirects: 0 });
    expect(response.status()).toBe(302);
    const location = response.headers().location;
    expect(location).toContain("/storage/v1/object/sign/receipts/");
    const receipt = await page.request.get(location);
    expect(receipt.ok()).toBe(true);
    expect((await receipt.body()).length).toBeGreaterThan(0);
    expect(receipt.headers()["content-type"]).toMatch(filename.endsWith(".pdf") ? /application\/pdf/ : /image\//);
  });
}
