import { test, expect } from "./test";
import { authPath, groups, localAdmin, setupMetadata, transactionRow, uniqueDescription } from "./support";
import { MAX_RECEIPT_FILE_SIZE_BYTES } from "../lib/receipt-upload";

test.use({ storageState: authPath("memberA") });

function makePdfBuffer(size: number): Buffer {
  const chunks: Buffer[] = [];
  let length = 0;
  const append = (value: string): number => {
    const chunk = Buffer.from(value, "ascii");
    const start = length;
    chunks.push(chunk);
    length += chunk.length;
    return start;
  };

  append("%PDF-1.4\n");
  const offsets = [
    append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n"),
    append("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n"),
    append("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>\nendobj\n"),
  ];
  const pageContent = "BT /F1 18 Tf 72 720 Td (Receipt upload E2E) Tj ET\n";
  offsets.push(append(`4 0 obj\n<< /Length ${Buffer.byteLength(pageContent, "ascii")} >>\nstream\n${pageContent}endstream\nendobj\n`));
  offsets.push(append("5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n"));

  const xrefOffset = length;
  append("xref\n0 6\n0000000000 65535 f \n");
  for (const offset of offsets) append(`${String(offset).padStart(10, "0")} 00000 n \n`);
  append(`trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n${xrefOffset}\n%%EOF\n`);

  const pdf = Buffer.concat(chunks);
  if (pdf.length > size) throw new Error("PDF template exceeds the requested byte size");
  return Buffer.concat([pdf, Buffer.alloc(size - pdf.length, 0x20)]);
}

test("uploads an exact-limit PDF directly to Storage and rejects limit plus one in the client", async ({ page }) => {
  test.setTimeout(120_000);
  const description = uniqueDescription("10 MiB direct receipt");
  const metadata = await setupMetadata();
  await page.goto("/applications");
  await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
  const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
  await dialog.getByLabel("日付", { exact: true }).fill(metadata.date.replaceAll("-", "/"));
  await dialog.getByLabel("金額 (円)", { exact: true }).fill("100");
  await dialog.getByRole("combobox", { name: "会計グループ", exact: true }).click();
  await page.getByRole("option", { name: groups.team.name, exact: true }).click();
  await dialog.getByLabel("概要", { exact: true }).fill(description);

  const receiptInput = dialog.getByLabel("領収書データ (任意)", { exact: true })
    .and(dialog.locator('input[type="file"]'));
  await receiptInput.setInputFiles({
    name: "receipt-too-large.pdf",
    mimeType: "application/pdf",
    buffer: makePdfBuffer(MAX_RECEIPT_FILE_SIZE_BYTES + 1),
  });
  await expect(dialog.getByRole("alert")).toHaveText("ファイルサイズが大きすぎます（最大10MB）");

  await receiptInput.setInputFiles({
    name: "receipt-exact-limit.pdf",
    mimeType: "application/pdf",
    buffer: makePdfBuffer(MAX_RECEIPT_FILE_SIZE_BYTES),
  });
  await expect(dialog.getByText("receipt-exact-limit.pdf", { exact: false })).toBeVisible();
  await dialog.getByRole("button", { name: "登録する", exact: true }).click();
  await expect(dialog).toBeHidden();

  const row = transactionRow(page, description);
  await expect(row).toBeVisible();
  await expect(row).toContainText("受付中");
  await expect(row.getByRole("link", { name: "表示", exact: true })).toBeVisible();

  const { data: transaction, error } = await localAdmin()
    .from("transactions")
    .select("receipt_url")
    .eq("description", description)
    .single();
  expect(error).toBeNull();
  expect(transaction?.receipt_url).toMatch(/^[0-9a-f-]+\/[0-9a-f-]+\.pdf$/);
  const { data: storedFile, error: infoError } = await localAdmin()
    .storage.from("receipts").info(transaction!.receipt_url!);
  expect(infoError).toBeNull();
  expect(storedFile?.size).toBe(MAX_RECEIPT_FILE_SIZE_BYTES);
  expect(storedFile?.contentType).toBe("application/pdf");

  // Issuance recorded an intent and completion verified it (size, MIME and leading bytes).
  const { data: intent, error: intentError } = await localAdmin()
    .from("receipt_upload_intents")
    .select("owner_id, expected_size, expected_mime, verified_at, deleted_at")
    .eq("path", transaction!.receipt_url!)
    .single();
  expect(intentError).toBeNull();
  expect(intent).toMatchObject({
    expected_size: MAX_RECEIPT_FILE_SIZE_BYTES,
    expected_mime: "application/pdf",
    deleted_at: null,
  });
  expect(intent?.verified_at).not.toBeNull();
  expect(transaction!.receipt_url!.startsWith(`${intent?.owner_id}/`)).toBe(true);
});
