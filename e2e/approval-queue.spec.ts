import { randomUUID } from "node:crypto";
import { test, expect, type Locator, type Page } from "@playwright/test";
import {
  authPath,
  groups,
  localAdmin,
  seedExpense,
  seedSubsidyItem,
  setupMetadata,
  transactionRow,
  uniqueDescription,
  users,
} from "./support";

// The queue loads the 200 oldest pending rows, so a long-lived local database
// can hide freshly seeded rows. Fail with the cause instead of a locator timeout.
const QUEUE_LIMIT = 200;
const QUEUE_HEADROOM = 20;

test.beforeAll(async () => {
  const { count, error } = await localAdmin()
    .from("transactions")
    .select("id", { count: "exact", head: true })
    .eq("approval_status", "pending")
    .is("deleted_at", null)
    .neq("transaction_kind", "transfer");
  expect(error).toBeNull();
  expect(
    count ?? 0,
    "Too many pending rows for the approval queue cap; run `supabase db reset` and retry",
  ).toBeLessThan(QUEUE_LIMIT - QUEUE_HEADROOM);
});

function queue(page: Page): Locator {
  return page.getByRole("region", { name: "承認待ちの申請" });
}

function queueRow(page: Page, description: string): Locator {
  return queue(page).getByRole("row").filter({ hasText: description });
}

async function openHome(page: Page): Promise<void> {
  await page.goto("/");
  await expect(page.getByRole("heading", { level: 1, name: "ホーム" })).toBeVisible();
}

test.describe("accounting approval queue", () => {
  test.use({ storageState: authPath("accounting") });

  test("lists pending rows of every group, approves one inline and rejects another with a reason", async ({ page }) => {
    const teamDescription = uniqueDescription("queue team");
    const openDescription = uniqueDescription("queue open");
    const teamId = await seedExpense("memberB", teamDescription, groups.team.id);
    const openId = await seedExpense("memberB", openDescription, groups.open.id);

    await openHome(page);
    const teamRow = queueRow(page, teamDescription);
    const openRow = queueRow(page, openDescription);
    await expect(teamRow).toBeVisible();
    await expect(teamRow).toContainText(groups.team.name);
    await expect(teamRow).toContainText(users.memberB.name);
    await expect(openRow).toBeVisible();
    await expect(openRow).toContainText(groups.open.name);

    // Approve inline: the row leaves the queue and the decision is stored.
    await teamRow.getByRole("button", { name: "承認する", exact: true }).click();
    await page.getByRole("alertdialog").getByRole("button", { name: "承認する", exact: true }).click();
    await expect(page.getByText("承認しました", { exact: true })).toBeVisible();
    await expect(page.getByRole("alertdialog")).toHaveCount(0);
    await expect(teamRow).toHaveCount(0);

    // Reject inline: a reason is required.
    const reason = `宛名が違います ${randomUUID()}`;
    await openRow.getByRole("button", { name: "却下する", exact: true }).click();
    const dialog = page.getByRole("alertdialog");
    const confirm = dialog.getByRole("button", { name: "却下する", exact: true });
    await expect(confirm).toBeDisabled();
    await dialog.getByLabel("却下理由（必須）").fill("   ");
    await expect(confirm).toBeDisabled();
    await dialog.getByLabel("却下理由（必須）").fill(reason);
    await confirm.click();
    await expect(page.getByText("却下しました", { exact: true })).toBeVisible();
    await expect(page.getByRole("alertdialog")).toHaveCount(0);
    await expect(openRow).toHaveCount(0);

    const admin = localAdmin();
    const metadata = await setupMetadata();
    const { data: approved, error: approvedError } = await admin.from("transactions")
      .select("approval_status, approved_by").eq("id", teamId).single();
    expect(approvedError).toBeNull();
    expect(approved).toEqual({ approval_status: "approved", approved_by: metadata.userIds.accounting });
    const { data: rejected, error: rejectedError } = await admin.from("transactions")
      .select("approval_status, rejected_reason").eq("id", openId).single();
    expect(rejectedError).toBeNull();
    expect(rejected).toEqual({ approval_status: "rejected", rejected_reason: reason });
  });

  test("shows the approved row as 承認済 in the ledger", async ({ page }) => {
    const description = uniqueDescription("queue ledger");
    await seedExpense("memberB", description);
    await openHome(page);
    const row = queueRow(page, description);
    await expect(row).toBeVisible();
    await row.getByRole("button", { name: "承認する", exact: true }).click();
    await page.getByRole("alertdialog").getByRole("button", { name: "承認する", exact: true }).click();
    await expect(page.getByText("承認しました", { exact: true })).toBeVisible();
    await expect(page.getByRole("alertdialog")).toHaveCount(0);
    await expect(row).toHaveCount(0);

    await page.goto("/ledger");
    await page.getByRole("combobox", { name: "会計グループ", exact: true }).click();
    await page.getByRole("option", { name: groups.team.name, exact: true }).click();
    await expect(transactionRow(page, description)).toContainText("承認済");
  });

  test("excludes the viewer's own pending row but shows another approver's", async ({ page }) => {
    const ownDescription = uniqueDescription("queue own");
    const adminDescription = uniqueDescription("queue admin row");
    await seedExpense("accounting", ownDescription);
    await seedExpense("admin", adminDescription);

    await openHome(page);
    await expect(queueRow(page, adminDescription)).toBeVisible();
    await expect(queueRow(page, ownDescription)).toHaveCount(0);
  });

  test("sorts by amount and defaults to the oldest submission first", async ({ page }) => {
    const small = uniqueDescription("queue small");
    const large = uniqueDescription("queue large");
    await seedExpense("memberB", small, groups.team.id, -111);
    await seedExpense("memberB", large, groups.team.id, -99999);

    await openHome(page);
    await expect(queueRow(page, small)).toBeVisible();
    await expect(queueRow(page, large)).toBeVisible();

    const order = async (): Promise<[number, number]> => {
      const texts = await queue(page).getByRole("row").allTextContents();
      return [
        texts.findIndex((text) => text.includes(small)),
        texts.findIndex((text) => text.includes(large)),
      ];
    };

    // Default: oldest submission first, so the first seeded row comes first.
    const [smallDefault, largeDefault] = await order();
    expect(smallDefault).toBeGreaterThan(-1);
    expect(smallDefault).toBeLessThan(largeDefault);

    const amountHeader = queue(page).getByRole("columnheader", { name: "金額" });
    await amountHeader.getByRole("button").click();
    const [smallAsc, largeAsc] = await order();
    expect(smallAsc).toBeLessThan(largeAsc);

    await amountHeader.getByRole("button").click();
    const [smallDesc, largeDesc] = await order();
    expect(largeDesc).toBeLessThan(smallDesc);
  });

  test("shows a count and a link to 支援金管理 for pending subsidy applications", async ({ page }) => {
    await seedSubsidyItem(uniqueDescription("queue subsidy"), "pending");
    const metadata = await setupMetadata();
    const { count, error } = await localAdmin()
      .from("subsidy_items")
      .select("id", { count: "exact", head: true })
      .eq("status", "pending")
      .is("deleted_at", null)
      .eq("fiscal_year_id", metadata.fiscalYear);
    expect(error).toBeNull();

    await openHome(page);
    const summary = page.getByRole("region", { name: "受付待ちの支援金申請" });
    await expect(summary).toBeVisible();
    await expect(summary).toContainText(`${count}件`);
    const link = summary.getByRole("link", { name: "支援金管理を開く", exact: true });
    await expect(link).toHaveAttribute("href", "/subsidies/manage");
  });
});

test.describe("admin approval queue", () => {
  test.use({ storageState: authPath("admin") });

  test("hides the admin's own pending row but shows 会計's", async ({ page }) => {
    const ownDescription = uniqueDescription("queue admin own");
    const accountingDescription = uniqueDescription("queue accounting row");
    await seedExpense("admin", ownDescription);
    await seedExpense("accounting", accountingDescription);

    await openHome(page);
    await expect(queueRow(page, accountingDescription)).toBeVisible();
    await expect(queueRow(page, ownDescription)).toHaveCount(0);
  });
});

for (const role of ["memberA", "president", "general", "leader"] as const) {
  test.describe(`${role} home`, () => {
    test.use({ storageState: authPath(role) });

    test("has no approval queue or subsidy summary", async ({ page }) => {
      await openHome(page);
      await expect(page.getByText("あなたの申請状況")).toBeVisible();
      await expect(page.getByRole("region", { name: "承認待ちの申請" })).toHaveCount(0);
      await expect(page.getByRole("region", { name: "受付待ちの支援金申請" })).toHaveCount(0);
    });
  });
}
