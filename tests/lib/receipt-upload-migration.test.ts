import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  ALLOWED_RECEIPT_MIME_TYPES,
  MAX_RECEIPT_FILE_SIZE_BYTES,
  RECEIPT_MIME_EXTENSIONS,
} from "@/lib/receipt-upload";

const migrationPath = "supabase/migrations/20261210130000_reconcile_receipts_bucket_limits.sql";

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

const guardMigrationPath =
  "supabase/migrations/20261224100000_issue183_receipt_attachment_guard.sql";

describe("receipt attachment guard migration", () => {
  it("maps extensions to MIME types exactly like RECEIPT_MIME_EXTENSIONS", () => {
    const migration = readFileSync(guardMigrationPath, "utf8");
    const functionBody = migration.match(
      /CREATE FUNCTION private\.receipt_mime_for_extension[\s\S]*?\$\$;/i,
    )?.[0];
    expect(functionBody).toBeDefined();

    const sqlPairs = [...functionBody!.matchAll(/WHEN '([^']+)' THEN '([^']+)'/gi)].map(
      (match) => [match[2], match[1]] as const,
    );
    const tsPairs = Object.entries(RECEIPT_MIME_EXTENSIONS);

    expect(sqlPairs).toHaveLength(tsPairs.length);
    expect(Object.fromEntries(sqlPairs)).toEqual(Object.fromEntries(tsPairs));
  });
});
