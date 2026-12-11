import { createHash, randomBytes } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { chromium, expect, type FullConfig } from "@playwright/test";
import type { User } from "@supabase/supabase-js";
import {
  authPath, groups, localAdmin, metadataPath, users,
  type SetupMetadata, type UserRole,
} from "./support";

const PROVISIONAL_ROLE_NAME = "仮部員";
const LEGACY_PROVISIONAL_ROLE_ID = "e2e00000-0000-4000-8000-000000000016";

export default async function globalSetup(config: FullConfig): Promise<void> {
  const admin = localAdmin();
  const password = process.env.E2E_PASSWORD || randomBytes(32).toString("base64url");
  await mkdir("e2e/.auth", { recursive: true, mode: 0o700 });

  const { error: groupError } = await admin.from("accounting_groups").upsert(
    Object.values(groups).map((group) => ({ ...group, is_active: true })),
  );
  if (groupError) throw groupError;

  // Note: the global 会計 and OG fixture roles below still duplicate seeded roles of the same
  // name. Nothing needs them to be unique today; if an RPC starts to, reuse the seeded role
  // as done for 仮部員 right after this list (same trap).
  const roles = [
    { id: "e2e00000-0000-4000-8000-000000000011", name: "E2E Member", type: "general", accounting_group_id: groups.team.id },
    { id: "e2e00000-0000-4000-8000-000000000012", name: "会計", type: "accounting", accounting_group_id: null },
    { id: "e2e00000-0000-4000-8000-000000000013", name: "E2E Admin", type: "admin", accounting_group_id: null },
    { id: "e2e00000-0000-4000-8000-000000000014", name: "部長", type: "general", accounting_group_id: null },
    { id: "e2e00000-0000-4000-8000-000000000015", name: "E2E Leader", type: "leader", accounting_group_id: groups.team.id },
    { id: "e2e00000-0000-4000-8000-000000000017", name: "OG", type: "general", accounting_group_id: null },
  ];
  const { error: roleError } = await admin.from("roles").upsert(roles);
  if (roleError) throw roleError;

  // initialize_member (the addMember RPC) needs exactly one global role named 仮部員, and the
  // seed migration already creates it. Reuse that role: a second fixture role with the same
  // name makes every member add fail with "missing or ambiguous". Older runs created a fixture
  // copy (id ...16); remove it so a reused local database is unambiguous again. Its
  // user_roles rows cascade and are rebuilt for the fixture users below.
  const { error: staleProvisionalError } = await admin.from("roles").delete().eq("id", LEGACY_PROVISIONAL_ROLE_ID);
  if (staleProvisionalError) throw staleProvisionalError;
  const { data: provisionalRoles, error: provisionalError } = await admin.from("roles")
    .select("id").eq("name", PROVISIONAL_ROLE_NAME).is("accounting_group_id", null);
  if (provisionalError) throw provisionalError;
  if (provisionalRoles.length !== 1) {
    throw new Error(`Expected exactly one seeded ${PROVISIONAL_ROLE_NAME} role, found ${provisionalRoles.length}`);
  }
  const provisionalRoleId = provisionalRoles[0].id;
  const assignments: Record<UserRole, string[]> = {
    memberA: [roles[0].id], memberB: [roles[0].id],
    // The current non-club INSERT policy also requires a group assignment for
    // accounting; keep this realistic membership without granting admin rights.
    accounting: [roles[1].id, roles[0].id], admin: [roles[2].id],
    president: [roles[3].id], leader: [roles[4].id],
    general: [],
    tier7: [provisionalRoleId],
    tier7Admin: [roles[5].id, roles[2].id],
    former: [],
  };

  const existingUsers: User[] = [];
  for (let page = 1; ; page++) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 100 });
    if (error) throw error;
    existingUsers.push(...data.users);
    if (data.users.length < 100) break;
  }
  const userIds = {} as Record<UserRole, string>;
  for (const role of Object.keys(users) as UserRole[]) {
    const user = users[role];
    const email = `${user.studentNumber}@ed.tus.ac.jp`;
    const existing = existingUsers.find((entry) => entry.email === email);
    if (existing && existing.app_metadata.e2e !== true) {
      throw new Error(`Refusing to overwrite a non-E2E account: ${role}`);
    }
    const result = existing
      ? await admin.auth.admin.updateUserById(existing.id, { password, email_confirm: true })
      : await admin.auth.admin.createUser({ email, password, email_confirm: true, app_metadata: { e2e: true } });
    if (result.error) throw result.error;
    const id = result.data.user.id;
    userIds[role] = id;
    const { error: profileError } = await admin.from("profiles").upsert({
      id, name: user.name, student_number: user.studentNumber, grade: 2, deleted_at: null,
    });
    if (profileError) throw profileError;
    const { error: clearError } = await admin.from("user_roles").delete().eq("user_id", id);
    if (clearError) throw clearError;
    if (assignments[role].length > 0) {
      const { error: assignmentError } = await admin.from("user_roles").insert(
        assignments[role].map((roleId) => ({ user_id: id, role_id: roleId })),
      );
      if (assignmentError) throw assignmentError;
    }
  }

  // Account ownership was checked above. Delete only these E2E account
  // hashes and user IDs, so repeated suites do not inherit fixed-window limits.
  const hash = (key: string): string => createHash("sha256").update(key).digest("hex");
  for (const [bucket, keys] of [
    ["login-account", Object.values(users).map((user) => user.studentNumber)],
    ["upload", Object.values(userIds)],
  ] as const) {
    const { error } = await admin.from("rate_limit_hits").delete()
      .eq("bucket", bucket).in("key_hash", keys.map(hash));
    if (error) throw error;
  }

  const { error: historicalYearError } = await admin.from("fiscal_years").upsert({
    year: 2025, start_date: "2025-04-01", end_date: "2026-03-31", is_current: false,
  }, { onConflict: "year", ignoreDuplicates: true });
  if (historicalYearError) throw historicalYearError;
  const { data: fy, error: fyError } = await admin.from("fiscal_years")
    .select("year, start_date").eq("is_current", true).single();
  if (fyError) throw fyError;
  const { data: wallet, error: walletError } = await admin.from("financial_accounts")
    .select("id").eq("type", "cash").eq("is_active", true).order("display_order").limit(1).single();
  if (walletError) throw walletError;
  const { data: club, error: clubError } = await admin.from("accounting_groups")
    .select("id").eq("type", "club").single();
  if (clubError) throw clubError;

  const formerHistoryId = "e2e00000-0000-4000-8000-000000000041";
  const formerReceiptPath = `${userIds.former}/former-history.png`;
  const { error: formerReceiptError } = await admin.storage.from("receipts").upload(
    formerReceiptPath,
    await readFile("e2e/fixtures/receipt.png"),
    { upsert: true, contentType: "image/png" },
  );
  if (formerReceiptError) throw formerReceiptError;
  const { error: formerTxError } = await admin.from("transactions").upsert({
    id: formerHistoryId,
    date: "2025-05-01",
    amount: -1234,
    description: "E2E Former Own History",
    accounting_group_id: groups.team.id,
    fiscal_year_id: 2025,
    financial_account_id: wallet.id,
    transaction_kind: "expense",
    approval_status: "refunded",
    receipt_url: formerReceiptPath,
    created_by: userIds.former,
  }, { onConflict: "id" });
  if (formerTxError) throw formerTxError;

  const tier7ReceiptPath = `${userIds.tier7}/tier7-own.png`;
  const { error: tier7ReceiptError } = await admin.storage.from("receipts").upload(
    tier7ReceiptPath,
    await readFile("e2e/fixtures/receipt.png"),
    { upsert: true, contentType: "image/png" },
  );
  if (tier7ReceiptError) throw tier7ReceiptError;
  const tier7AdminReceiptPath = `${userIds.tier7Admin}/tier7-admin-own.png`;
  const { error: tier7AdminReceiptError } = await admin.storage.from("receipts").upload(
    tier7AdminReceiptPath,
    await readFile("e2e/fixtures/receipt.png"),
    { upsert: true, contentType: "image/png" },
  );
  if (tier7AdminReceiptError) throw tier7AdminReceiptError;
  const otherReceiptPath = `${userIds.memberA}/other-user.png`;
  const { error: otherReceiptError } = await admin.storage.from("receipts").upload(
    otherReceiptPath,
    await readFile("e2e/fixtures/receipt.png"),
    { upsert: true, contentType: "image/png" },
  );
  if (otherReceiptError) throw otherReceiptError;
  const { error: tier7TxError } = await admin.from("transactions").upsert({
    id: "e2e00000-0000-4000-8000-000000000042",
    date: fy.start_date,
    amount: -4321,
    description: "E2E Tier 7 Own History",
    accounting_group_id: groups.team.id,
    fiscal_year_id: fy.year,
    financial_account_id: wallet.id,
    transaction_kind: "expense",
    approval_status: "refunded",
    receipt_url: tier7ReceiptPath,
    created_by: userIds.tier7,
  }, { onConflict: "id" });
  if (tier7TxError) throw tier7TxError;
  const { error: tier7AdminTxError } = await admin.from("transactions").upsert({
    id: "e2e00000-0000-4000-8000-000000000046",
    date: fy.start_date,
    amount: -5432,
    description: "E2E Tier 7 Combined Own History",
    accounting_group_id: groups.team.id,
    fiscal_year_id: fy.year,
    financial_account_id: wallet.id,
    transaction_kind: "expense",
    approval_status: "refunded",
    receipt_url: tier7AdminReceiptPath,
    created_by: userIds.tier7Admin,
  }, { onConflict: "id" });
  if (tier7AdminTxError) throw tier7AdminTxError;

  const visibilityRows = [
    {
      id: "e2e00000-0000-4000-8000-000000000043",
      description: "E2E General Open Visibility",
      accounting_group_id: groups.open.id,
      created_by: userIds.memberA,
      receipt_url: null,
    },
    {
      id: "e2e00000-0000-4000-8000-000000000044",
      description: "E2E General Restricted Hidden",
      accounting_group_id: groups.team.id,
      created_by: userIds.memberA,
      receipt_url: null,
    },
    {
      id: "e2e00000-0000-4000-8000-000000000045",
      description: "E2E Other User Receipt",
      accounting_group_id: groups.team.id,
      created_by: userIds.memberA,
      receipt_url: otherReceiptPath,
    },
  ].map((row) => ({
    ...row,
    date: fy.start_date,
    amount: -321,
    fiscal_year_id: fy.year,
    financial_account_id: wallet.id,
    transaction_kind: "expense",
    approval_status: "refunded" as const,
  }));
  const { error: visibilityError } = await admin.from("transactions").upsert(visibilityRows, {
    onConflict: "id",
  });
  if (visibilityError) throw visibilityError;
  const metadata: SetupMetadata = {
    userIds, fiscalYear: fy.year, date: fy.start_date,
    financialAccountId: wallet.id, clubGroupId: club.id, provisionalRoleId,
  };
  await writeFile(metadataPath, JSON.stringify(metadata), { mode: 0o600 });

  const browser = await chromium.launch();
  // A fresh documentation-range IP per run avoids clearing any shared IP row.
  // All E2E accounts share this bucket, within the 20-attempt/IP limit.
  const clientIp = `2001:db8:${randomBytes(10).toString("hex").match(/.{4}/g)!.join(":")}:1`;
  try {
    for (const role of Object.keys(users) as UserRole[]) {
      const context = await browser.newContext({
        baseURL: config.projects[0].use.baseURL,
        extraHTTPHeaders: { "x-forwarded-for": clientIp },
      });
      try {
        const page = await context.newPage();
        await page.goto("/login");
        await page.getByLabel("学籍番号（7桁）").fill(users[role].studentNumber);
        await page.getByLabel("パスワード", { exact: true }).fill(password);
        await page.getByRole("button", { name: "ログイン", exact: true }).click();
        await expect(page).toHaveURL(`${config.projects[0].use.baseURL}/`);
        await expect(page.getByRole("main")).toBeVisible();
        await context.storageState({ path: authPath(role) });
      } finally {
        await context.close();
      }
    }
  } finally {
    await browser.close();
  }
}
