import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { expect, type Locator, type Page } from "@playwright/test";
import type { Database } from "../lib/database.types";

export const groups = {
  team: { id: "e2e00000-0000-4000-8000-000000000001", name: "E2E Team", type: "team" },
  open: { id: "e2e00000-0000-4000-8000-000000000002", name: "E2E Open", type: "general" },
} as const;

export const users = {
  memberA: { studentNumber: "9900001", name: "E2E Member A" },
  memberB: { studentNumber: "9900002", name: "E2E Member B" },
  accounting: { studentNumber: "9900003", name: "E2E Accounting" },
  admin: { studentNumber: "9900004", name: "E2E Admin" },
  president: { studentNumber: "9900005", name: "E2E President" },
  leader: { studentNumber: "9900006", name: "E2E Leader" },
  general: { studentNumber: "9900007", name: "E2E General" },
  tier7: { studentNumber: "9900008", name: "E2E Tier 7" },
  tier7Admin: { studentNumber: "9900009", name: "E2E Tier 7 Admin" },
  former: { studentNumber: "9900010", name: "E2E Former Member" },
} as const;
export type UserRole = keyof typeof users;
export const authPath = (role: UserRole): string => path.resolve("e2e/.auth", `${role}.json`);
export const metadataPath = path.resolve("e2e/.auth/metadata.json");

export type SetupMetadata = {
  userIds: Record<UserRole, string>;
  fiscalYear: number;
  date: string;
  financialAccountId: string;
  clubGroupId: string;
  // The seeded global 仮部員 role (Tier 7 fixtures hold it; initialize_member needs it unique).
  provisionalRoleId: string;
};

// Refuse remote credentials before making any admin API call. Public build-time
// values must point at this same local stack; .env.local is intentionally not read.
export function localAdmin(): SupabaseClient<Database> {
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) throw new Error("Export local SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY first");
  const parsed = new URL(url);
  if (parsed.protocol !== "http:" || !["127.0.0.1", "localhost", "[::1]"].includes(parsed.hostname)) {
    throw new Error("E2E admin access is restricted to the local Supabase stack");
  }
  if (process.env.NEXT_PUBLIC_SUPABASE_URL !== url || !process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY) {
    throw new Error("Export matching local NEXT_PUBLIC_SUPABASE_* values before building and testing");
  }
  return createClient<Database>(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

export function localAnon(): SupabaseClient<Database> {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new Error("Export local NEXT_PUBLIC_SUPABASE_* values first");
  const parsed = new URL(url);
  if (parsed.protocol !== "http:" || !["127.0.0.1", "localhost", "[::1]"].includes(parsed.hostname)) {
    throw new Error("E2E anonymous access is restricted to the local Supabase stack");
  }
  if (process.env.SUPABASE_URL !== url) {
    throw new Error("Export matching local SUPABASE_URL before running E2E");
  }
  return createClient<Database>(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

// Anon-key client signed in as an E2E user, for asserting what RLS exposes to
// that role. The password is random per run, so mint a one-time token with the
// admin API and verify it instead of signing in with a password.
export async function localUserClient(role: UserRole): Promise<SupabaseClient<Database>> {
  const { data, error } = await localAdmin().auth.admin.generateLink({
    type: "magiclink",
    email: `${users[role].studentNumber}@ed.tus.ac.jp`,
  });
  if (error) throw error;
  const client = localAnon();
  const { error: verifyError } = await client.auth.verifyOtp({
    type: "magiclink",
    token_hash: data.properties.hashed_token,
  });
  if (verifyError) throw verifyError;
  return client;
}

export async function setupMetadata(): Promise<SetupMetadata> {
  return JSON.parse(await readFile(metadataPath, "utf8")) as SetupMetadata;
}

export function uniqueDescription(label: string): string {
  return `E2E ${label} ${randomUUID()}`;
}

export function transactionRow(page: Page, description: string): Locator {
  return page.getByRole("row").filter({ hasText: description });
}

export async function openLedger(page: Page, groupName: string): Promise<void> {
  await page.goto("/ledger");
  await page.getByRole("combobox", { name: "会計グループ", exact: true }).click();
  await page.getByRole("option", { name: groupName, exact: true }).click();
  await expect(page.getByRole("heading", { level: 1 })).toContainText(groupName);
}

// Prepare an independent pending row; authorization and approval are exercised
// through the UI. Every test owns a unique row, including retries and reruns.
export async function seedExpense(
  owner: UserRole,
  description: string,
  groupId: string = groups.team.id,
  amount = -1234,
): Promise<string> {
  const admin = localAdmin();
  const metadata = await setupMetadata();
  const id = randomUUID();
  const { error } = await admin.from("transactions").insert({
    id,
    date: metadata.date,
    amount,
    description,
    accounting_group_id: groupId,
    fiscal_year_id: metadata.fiscalYear,
    financial_account_id: metadata.financialAccountId,
    created_by: metadata.userIds[owner],
    transaction_kind: "expense",
    approval_status: "pending",
  });
  if (error) throw error;
  return id;
}

export async function seedSubsidyItem(
  name: string,
  status: Database["public"]["Enums"]["subsidy_status"],
): Promise<string> {
  const admin = localAdmin();
  const metadata = await setupMetadata();
  const id = randomUUID();
  const { error } = await admin.from("subsidy_items").insert({
    id,
    category: "activity",
    term: 1,
    expense_type: "equipment",
    accounting_group_id: groups.team.id,
    applicant_id: metadata.userIds.memberA,
    fiscal_year_id: metadata.fiscalYear,
    name,
    requested_amount: 3000,
    approved_amount: 2000,
    actual_amount: 1000,
    receipt_url: "e2e-receipt.png",
    justification: "E2E status workflow",
    status,
  });
  if (error) throw error;
  return id;
}

export async function submitExpense(page: Page, description: string, filename: string): Promise<Locator> {
  const metadata = await setupMetadata();
  await page.goto("/applications");
  await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
  const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
  await dialog.getByLabel("日付", { exact: true }).fill(metadata.date.replaceAll("-", "/"));
  await dialog.getByLabel("金額 (円)", { exact: true }).fill("1234");
  await dialog.getByRole("combobox", { name: "会計グループ", exact: true }).click();
  await page.getByRole("option", { name: groups.team.name, exact: true }).click();
  await dialog.getByLabel("概要", { exact: true }).fill(description);
  // The shared dropzone exposes its hidden file input through aria-labelledby.
  // Do not click the dropzone, which would open the native file picker.
  const receiptInput = dialog.getByLabel("領収書データ (任意)", { exact: true })
    .and(dialog.locator('input[type="file"]'));
  await expect(receiptInput).toHaveCount(1);
  await receiptInput.setInputFiles(path.resolve("e2e/fixtures", filename));
  await expect(dialog.getByText(filename, { exact: false })).toBeVisible();
  await dialog.getByRole("button", { name: "登録する", exact: true }).click();
  await expect(dialog).toBeHidden();
  const row = transactionRow(page, description);
  await expect(row).toBeVisible();
  await expect(row).toContainText("受付中");
  return row;
}
