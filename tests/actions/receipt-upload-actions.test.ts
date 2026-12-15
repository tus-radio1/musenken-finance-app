import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MAX_RECEIPT_FILE_SIZE_BYTES } from "@/lib/receipt-upload";

const USER_ID = "11111111-1111-4111-8111-111111111111";
const OWNED_PDF = `${USER_ID}/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf`;

const state: {
  auth: { ok: true; context: { userId: string }; access: object } | { ok: false; error: string };
  tier7: boolean;
  rateLimit: { success: boolean; resetAt: number };
} = {
  auth: { ok: true, context: { userId: USER_ID }, access: {} },
  tier7: false,
  rateLimit: { success: true, resetAt: 0 },
};

const SIGNED_DOWNLOAD_URL = "https://storage.example.test/object/sign/receipts/secret-download-token";
const PDF_HEAD = new TextEncoder().encode("%PDF-1.4\n%\u00e2\u00e3\u00cf\u00d3\n");

const callOrder: string[] = [];
const createSignedUploadUrl = vi.fn();
const createSignedUrl = vi.fn();
const info = vi.fn();
const remove = vi.fn();
const insertIntent = vi.fn();
const maybeSingleIntent = vi.fn();
const rpc = vi.fn();
const fetchMock = vi.fn();
const checkRateLimit = vi.fn();
const createAdminClient = vi.fn(() => ({
  storage: { from: () => ({ createSignedUploadUrl, createSignedUrl, info, remove }) },
  from: (table: string) => {
    if (table !== "receipt_upload_intents") throw new Error(`unexpected table ${table}`);
    return {
      insert: insertIntent,
      select: () => ({ eq: () => ({ maybeSingle: maybeSingleIntent }) }),
    };
  },
  rpc,
}));
const removeUnreferencedReceipt = vi.fn();
const reportError = vi.fn();

vi.mock("@/utils/supabase/server", () => ({
  createAdminClient,
}));
vi.mock("@/lib/receipt-storage", () => ({ removeUnreferencedReceipt }));
vi.mock("@/lib/report-error", () => ({ reportError }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: () => Promise.resolve(state.auth),
}));
vi.mock("@/lib/roles/permissions", () => ({ isTier7: () => state.tier7 }));
vi.mock("@/lib/rate-limit", () => ({ uploadRateLimiter: { check: checkRateLimit } }));

const { createReceiptUploadUrlAction, completeReceiptUploadAction } =
  await import("@/app/receipt-upload-actions");

function streamOf(...chunks: Uint8Array[]) {
  return new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) controller.enqueue(chunk);
      controller.close();
    },
  });
}

function rangedResponse(head: Uint8Array = PDF_HEAD) {
  return new Response(streamOf(head), { status: 206 });
}

beforeEach(() => {
  vi.clearAllMocks();
  callOrder.length = 0;
  vi.stubGlobal("fetch", fetchMock);
  insertIntent.mockImplementation(async () => {
    callOrder.push("insert");
    return { error: null };
  });
  maybeSingleIntent.mockResolvedValue({
    data: { owner_id: USER_ID, expected_size: 128, expected_mime: "application/pdf", deleted_at: null },
    error: null,
  });
  createSignedUrl.mockResolvedValue({ data: { signedUrl: SIGNED_DOWNLOAD_URL }, error: null });
  fetchMock.mockImplementation(async () => rangedResponse());
  rpc.mockResolvedValue({ data: true, error: null });
  state.auth = { ok: true, context: { userId: USER_ID }, access: {} };
  state.tier7 = false;
  state.rateLimit = { success: true, resetAt: 0 };
  checkRateLimit.mockImplementation(async () => state.rateLimit);
  createSignedUploadUrl.mockImplementation(async () => {
    callOrder.push("sign");
    return { data: { token: "opaque-token" }, error: null };
  });
  info.mockResolvedValue({ data: { size: 128, contentType: "application/pdf" }, error: null });
  remove.mockResolvedValue({ data: [], error: null });
  removeUnreferencedReceipt.mockResolvedValue(false);
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("createReceiptUploadUrlAction", () => {
  it("requires authentication and keeps the Tier 7 denial", async () => {
    state.auth = { ok: false, error: "ログインしてください" };
    expect(await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" })).toHaveProperty("error");
    expect(checkRateLimit).not.toHaveBeenCalled();
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();

    state.auth = { ok: true, context: { userId: USER_ID }, access: {} };
    state.tier7 = true;
    expect(await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" })).toEqual({ error: "申請の作成権限がありません" });
    expect(checkRateLimit).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();
  });

  it("rejects missing or malformed descriptors and extra client fields before signing", async () => {
    for (const input of [
      undefined,
      {},
      { size: 1 },
      { mimeType: "application/pdf" },
      { size: "1", mimeType: "application/pdf" },
      { size: 1.5, mimeType: "application/pdf" },
      { size: 0, mimeType: "application/pdf" },
      { size: -1, mimeType: "application/pdf" },
      { size: MAX_RECEIPT_FILE_SIZE_BYTES + 1, mimeType: "application/pdf" },
      { size: Number.MAX_SAFE_INTEGER + 1, mimeType: "application/pdf" },
      { size: 1, mimeType: "text/html" },
      { size: 1, mimeType: "application/pdf", filePath: OWNED_PDF },
      { size: 1, mimeType: "application/pdf", bucket: "receipts" },
    ]) {
      expect(await createReceiptUploadUrlAction(input)).toHaveProperty("error");
    }
    expect(checkRateLimit).not.toHaveBeenCalled();
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(remove).not.toHaveBeenCalled();
  });

  it("accepts exactly the limit and signs a server-generated path with upsert disabled", async () => {
    const result = await createReceiptUploadUrlAction({
      size: MAX_RECEIPT_FILE_SIZE_BYTES,
      mimeType: "application/pdf",
    });

    expect(result).toMatchObject({ success: true, token: "opaque-token" });
    const filePath = (result as { filePath: string }).filePath;
    expect(filePath).toMatch(new RegExp(`^${USER_ID}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.pdf$`));
    expect(createSignedUploadUrl).toHaveBeenCalledWith(filePath, { upsert: false });
    expect(checkRateLimit).toHaveBeenCalledOnce();
  });

  it("records the intent before signing, with the caller, descriptor and a two hours ten minutes expiry", async () => {
    const before = Date.now();
    const result = await createReceiptUploadUrlAction({ size: 4096, mimeType: "image/png" });
    const after = Date.now();

    const filePath = (result as { filePath: string }).filePath;
    expect(callOrder).toEqual(["insert", "sign"]);
    expect(insertIntent).toHaveBeenCalledOnce();
    expect(insertIntent).toHaveBeenCalledWith({
      path: filePath,
      owner_id: USER_ID,
      expected_size: 4096,
      expected_mime: "image/png",
      expires_at: expect.any(String),
    });
    const expiresAt = Date.parse(insertIntent.mock.calls[0][0].expires_at);
    const ttl = (2 * 60 + 10) * 60 * 1000;
    expect(expiresAt).toBeGreaterThanOrEqual(before + ttl);
    expect(expiresAt).toBeLessThanOrEqual(after + ttl);
  });

  it("fails closed without signing when the intent cannot be recorded", async () => {
    insertIntent.mockResolvedValue({ error: { message: "duplicate key private detail" } });

    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(reportError).toHaveBeenCalledWith({ message: "duplicate key private detail" }, "createReceiptUploadUrl Intent insert");
  });

  it("fails closed without signing when the intent insert rejects", async () => {
    insertIntent.mockRejectedValue(new Error("network private detail"));

    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
  });

  it("keeps the intent and returns the bounded error when signing fails after the insert", async () => {
    createSignedUploadUrl.mockResolvedValue({ data: null, error: { message: "storage down" } });

    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(insertIntent).toHaveBeenCalledOnce();
    expect(JSON.stringify(reportError.mock.calls)).not.toContain("opaque-token");
  });

  it("preserves the rate-limit denial message and spends one quota check per issuance", async () => {
    state.rateLimit = { success: false, resetAt: Date.now() + 120_000 };
    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "image/png" });
    expect(result).toEqual({ error: "アップロード回数の上限に達しました。2分後に再試行してください。" });
    expect(checkRateLimit).toHaveBeenCalledOnce();
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();
  });

  it("returns a bounded error when signing fails", async () => {
    createSignedUploadUrl.mockResolvedValue({ data: null, error: { message: "private storage detail" } });
    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(JSON.stringify(result)).not.toContain("private storage detail");
  });

  it("returns a bounded error when the signing promise rejects", async () => {
    createSignedUploadUrl.mockRejectedValue(new Error("private signing detail"));
    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(JSON.stringify(result)).not.toContain("private signing detail");
  });

  it("reports signing failures, a missing token and rejections to Sentry without changing the result", async () => {
    createSignedUploadUrl.mockResolvedValueOnce({ data: null, error: { message: "storage down" } });
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    createSignedUploadUrl.mockResolvedValueOnce({ data: {}, error: null });
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    createSignedUploadUrl.mockRejectedValueOnce(new Error("network"));
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(reportError).toHaveBeenCalledTimes(3);
    expect(reportError).toHaveBeenNthCalledWith(1, { message: "storage down" }, "createReceiptUploadUrl");
    expect(reportError).toHaveBeenNthCalledWith(2, expect.any(Error), "createReceiptUploadUrl");
  });

  it("does not report a rate-limit denial", async () => {
    state.rateLimit = { success: false, resetAt: Date.now() + 60_000 };
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(reportError).not.toHaveBeenCalled();
  });
});

describe("completeReceiptUploadAction", () => {
  it("checks ownership, reads the object metadata, and does not spend upload quota", async () => {
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });
    expect(info).toHaveBeenCalledWith(OWNED_PDF);
    expect(checkRateLimit).not.toHaveBeenCalled();
  });

  it("requires authentication and denies Tier 7", async () => {
    state.auth = { ok: false, error: "ログインしてください" };
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toHaveProperty("error");
    expect(info).not.toHaveBeenCalled();

    state.auth = { ok: true, context: { userId: USER_ID }, access: {} };
    state.tier7 = true;
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "申請の変更権限がありません" });
    expect(info).not.toHaveBeenCalled();
  });

  it("rejects foreign paths and traversal before Storage access", async () => {
    expect(await completeReceiptUploadAction({ filePath: `22222222-2222-4222-8222-222222222222/${OWNED_PDF}` })).toHaveProperty("error");
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/../other/receipt.pdf` })).toHaveProperty("error");
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/aaaaaaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf` })).toHaveProperty("error");
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/folder/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf` })).toHaveProperty("error");
    expect(info).not.toHaveBeenCalled();
  });

  it("fails closed when the object is missing or Storage metadata cannot be read", async () => {
    info.mockResolvedValueOnce({ data: null, error: { message: "missing" } });
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "アップロードした書類を確認できませんでした" });
    info.mockRejectedValueOnce(new Error("network details"));
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "アップロードした書類を確認できませんでした" });
    expect(remove).not.toHaveBeenCalled();
  });

  it("reports unexpected Storage failures but not a missing object (404)", async () => {
    info.mockResolvedValueOnce({ data: null, error: { message: "Object not found", statusCode: "404" } });
    await completeReceiptUploadAction({ filePath: OWNED_PDF });
    expect(reportError).not.toHaveBeenCalled();

    info.mockResolvedValueOnce({ data: null, error: { message: "storage down", statusCode: "500" } });
    await completeReceiptUploadAction({ filePath: OWNED_PDF });
    info.mockRejectedValueOnce(new Error("network details"));
    await completeReceiptUploadAction({ filePath: OWNED_PDF });

    expect(reportError).toHaveBeenCalledTimes(2);
    expect(reportError).toHaveBeenCalledWith(expect.anything(), "completeReceiptUpload");
  });

  it("fails closed on malformed metadata including absent, zero, fractional, or string sizes and missing MIME", async () => {
    const malformedMetadata = [
      { contentType: "application/pdf" },
      { size: 0, contentType: "application/pdf" },
      { size: 1.5, contentType: "application/pdf" },
      { size: "128", contentType: "application/pdf" },
      { size: 128 },
      { size: MAX_RECEIPT_FILE_SIZE_BYTES + 1, contentType: "application/pdf" },
      { size: 128, contentType: "text/html" },
    ];

    for (const data of malformedMetadata) {
      info.mockResolvedValueOnce({ data, error: null });
      expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    }
    expect(removeUnreferencedReceipt).toHaveBeenCalledTimes(malformedMetadata.length);
    expect(remove).not.toHaveBeenCalled();
  });

  it("keeps a referenced mismatched object and returns the verification error", async () => {
    info.mockResolvedValueOnce({ data: { size: 128, contentType: "image/png" }, error: null });
    removeUnreferencedReceipt.mockResolvedValueOnce(false);

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(remove).not.toHaveBeenCalled();
  });

  it("cleans an unreferenced mismatched object but still returns the verification error", async () => {
    info.mockResolvedValueOnce({ data: { size: 128, contentType: "image/png" }, error: null });
    removeUnreferencedReceipt.mockResolvedValueOnce(true);

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(remove).not.toHaveBeenCalled();
  });

  it("returns the metadata error even if protected cleanup unexpectedly rejects", async () => {
    info.mockResolvedValueOnce({ data: { size: 128, contentType: "image/png" }, error: null });
    removeUnreferencedReceipt.mockRejectedValueOnce(new Error("cleanup detail"));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    expect(remove).not.toHaveBeenCalled();
  });

  it("rejects a path with an unsupported extension", async () => {
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.txt` })).toHaveProperty("error");
    expect(info).not.toHaveBeenCalled();
  });
});

describe("completeReceiptUploadAction intent and content verification (Issue #183)", () => {
  const VERIFY_ERROR = { error: "アップロードした書類を確認できませんでした" };
  const METADATA_ERROR = { error: "書類の形式またはサイズが正しくありません" };

  function reportedText() {
    return JSON.stringify(reportError.mock.calls.map(([error, context]) => [
      error instanceof Error ? `${error.name}: ${error.message}` : error,
      context,
    ]));
  }

  it("verifies the intent, metadata and leading bytes, then marks the upload verified", async () => {
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });

    expect(maybeSingleIntent).toHaveBeenCalledOnce();
    expect(createSignedUrl).toHaveBeenCalledWith(OWNED_PDF, 60);
    expect(fetchMock).toHaveBeenCalledWith(SIGNED_DOWNLOAD_URL, expect.objectContaining({
      headers: { Range: "bytes=0-1023" },
    }));
    expect(rpc).toHaveBeenCalledWith("mark_receipt_upload_verified", { p_path: OWNED_PDF, p_owner_id: USER_ID });
    expect(removeUnreferencedReceipt).not.toHaveBeenCalled();
    expect(checkRateLimit).not.toHaveBeenCalled();
  });

  it("is idempotent: a repeated completion of a verified upload succeeds again", async () => {
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });
    expect(rpc).toHaveBeenCalledTimes(2);
    expect(checkRateLimit).not.toHaveBeenCalled();
  });

  it("refuses an upload that has no intent without touching Storage", async () => {
    maybeSingleIntent.mockResolvedValue({ data: null, error: null });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
    expect(info).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
    expect(removeUnreferencedReceipt).not.toHaveBeenCalled();
  });

  it("refuses an intent owned by someone else", async () => {
    maybeSingleIntent.mockResolvedValue({
      data: { owner_id: "22222222-2222-4222-8222-222222222222", expected_size: 128, expected_mime: "application/pdf", deleted_at: null },
      error: null,
    });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
    expect(info).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("refuses an intent whose object was already deleted by cleanup", async () => {
    maybeSingleIntent.mockResolvedValue({
      data: { owner_id: USER_ID, expected_size: 128, expected_mime: "application/pdf", deleted_at: "2026-12-15T00:00:00Z" },
      error: null,
    });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
    expect(info).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("fails closed and reports when the intent lookup fails", async () => {
    maybeSingleIntent.mockResolvedValue({ data: null, error: { message: "db down" } });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
    expect(reportError).toHaveBeenCalledWith({ message: "db down" }, "completeReceiptUpload Intent lookup");
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects a size that differs from the intent and removes the unreferenced object", async () => {
    info.mockResolvedValue({ data: { size: 129, contentType: "application/pdf" }, error: null });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(METADATA_ERROR);
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects a MIME type that differs from the intent and removes the unreferenced object", async () => {
    maybeSingleIntent.mockResolvedValue({
      data: { owner_id: USER_ID, expected_size: 128, expected_mime: "image/png", deleted_at: null },
      error: null,
    });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(METADATA_ERROR);
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects bytes that do not match the declared type, removing the object and never marking it verified", async () => {
    fetchMock.mockImplementation(async () => rangedResponse(new TextEncoder().encode("<html>not a pdf</html>")));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(METADATA_ERROR);
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects an empty body as a signature mismatch", async () => {
    fetchMock.mockImplementation(async () => rangedResponse(new Uint8Array()));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(METADATA_ERROR);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("verifies a PNG upload with its own signature", async () => {
    const pngPath = `${USER_ID}/bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb.png`;
    maybeSingleIntent.mockResolvedValue({
      data: { owner_id: USER_ID, expected_size: 128, expected_mime: "image/png", deleted_at: null },
      error: null,
    });
    info.mockResolvedValue({ data: { size: 128, contentType: "image/png" }, error: null });
    fetchMock.mockImplementation(async () => rangedResponse(Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0])));

    expect(await completeReceiptUploadAction({ filePath: pngPath })).toEqual({ success: true, filePath: pngPath });
    expect(rpc).toHaveBeenCalledWith("mark_receipt_upload_verified", { p_path: pngPath, p_owner_id: USER_ID });
  });

  it("fails closed and reports when the ranged read cannot be signed, fetched or answered", async () => {
    createSignedUrl.mockResolvedValueOnce({ data: null, error: { message: "sign failed" } });
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);

    fetchMock.mockRejectedValueOnce(new TypeError(`fetch failed ${SIGNED_DOWNLOAD_URL}`));
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);

    fetchMock.mockResolvedValueOnce(new Response("denied", { status: 403 }));
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);

    fetchMock.mockResolvedValueOnce(new Response(null, { status: 200 }));
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);

    expect(reportError).toHaveBeenCalledTimes(4);
    expect(removeUnreferencedReceipt).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("fails closed when the body stream breaks while reading", async () => {
    const broken = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.error(new Error("socket reset"));
      },
    });
    fetchMock.mockResolvedValueOnce(new Response(broken, { status: 206 }));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
    expect(reportError).toHaveBeenCalledOnce();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("never puts the signed download URL or the upload token into reported errors or results", async () => {
    createSignedUrl.mockResolvedValue({ data: { signedUrl: SIGNED_DOWNLOAD_URL }, error: null });
    fetchMock.mockRejectedValueOnce(new TypeError(`fetch failed ${SIGNED_DOWNLOAD_URL}`));
    const failed = await completeReceiptUploadAction({ filePath: OWNED_PDF });
    fetchMock.mockResolvedValueOnce(new Response("denied", { status: 500 }));
    const denied = await completeReceiptUploadAction({ filePath: OWNED_PDF });

    expect(reportedText()).not.toContain("secret-download-token");
    expect(reportedText()).not.toContain("storage.example.test");
    expect(JSON.stringify([failed, denied])).not.toContain("secret-download-token");
  });

  it("accepts a server that ignores Range (200) and reads only the leading bytes before cancelling", async () => {
    let cancelled = false;
    const chunk = new Uint8Array(512).fill(0x20);
    chunk.set(new TextEncoder().encode("%PDF-1.7"), 0);
    let sent = 0;
    const endless = new ReadableStream<Uint8Array>({
      pull(controller) {
        sent += 1;
        if (sent > 1000) {
          controller.error(new Error("read past the leading bytes"));
          return;
        }
        controller.enqueue(chunk);
      },
      cancel() {
        cancelled = true;
      },
    });
    fetchMock.mockResolvedValueOnce(new Response(endless, { status: 200 }));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });
    expect(cancelled).toBe(true);
    expect(sent).toBeLessThan(10);
  });

  it("uses only the first 1024 bytes when the response holds more", async () => {
    // The PDF header sits beyond byte 1024, so a full read would wrongly accept it.
    const body = new Uint8Array(2048).fill(0x20);
    body.set(new TextEncoder().encode("%PDF-1.7"), 1500);
    fetchMock.mockResolvedValueOnce(new Response(streamOf(body.subarray(0, 700), body.subarray(700)), { status: 200 }));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(METADATA_ERROR);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("reads a header split across several chunks", async () => {
    fetchMock.mockResolvedValueOnce(new Response(
      streamOf(new TextEncoder().encode("%P"), new TextEncoder().encode("DF-1.4")),
      { status: 206 },
    ));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });
  });

  it("returns the verification error when marking finds no live intent", async () => {
    rpc.mockResolvedValue({ data: false, error: null });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
  });

  it("returns the verification error and reports when marking fails", async () => {
    rpc.mockResolvedValue({ data: null, error: { message: "rpc down" } });

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual(VERIFY_ERROR);
    expect(reportError).toHaveBeenCalledWith({ message: "rpc down" }, "completeReceiptUpload Mark verified");
  });
});
