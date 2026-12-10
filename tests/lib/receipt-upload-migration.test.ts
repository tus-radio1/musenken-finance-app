import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  ALLOWED_RECEIPT_MIME_TYPES,
  MAX_RECEIPT_FILE_SIZE_BYTES,
} from "@/lib/receipt-upload";

const migrationPath = "supabase/migrations/20261210100000_reconcile_receipts_bucket_limits.sql";

describe("receipts bucket configuration migration", () => {
  it("matches the shared byte limit and exact MIME allowlist", () => {
    const migration = readFileSync(migrationPath, "utf8");
    const byteLimit = migration.match(/'receipts',\s*'receipts',\s*false,\s*(\d+),\s*ARRAY/i)?.[1];
    const mimeArray = migration.match(/ARRAY\[([\s\S]*?)\]/i)?.[1];
    const migrationMimeTypes = mimeArray?.match(/'([^']+)'/g)?.map((value) => value.slice(1, -1));

    expect(byteLimit).toBe(String(MAX_RECEIPT_FILE_SIZE_BYTES));
    expect(migrationMimeTypes).toBeDefined();
    expect([...migrationMimeTypes!].sort()).toEqual([...ALLOWED_RECEIPT_MIME_TYPES].sort());
  });
});
