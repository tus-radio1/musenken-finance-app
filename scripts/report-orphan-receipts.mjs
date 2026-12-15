// Read-only inventory: deliberately no delete mode or storage mutation API.
// Deletion of unattached uploads is scripts/cleanup-receipt-uploads.mjs.
import { createClient } from "@supabase/supabase-js";
import { auditReceiptNames } from "../lib/receipt-object-name.mjs";
import { classifyReceipts, collectReferences, INTENT_STATES } from "../lib/receipt-orphan-report.mjs";

const PAGE_SIZE = 500;
const url = process.env.SUPABASE_URL;
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
if (!url || !key) throw new Error("Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY");
const client = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

async function rows(table, columns, orderBy = "id") {
  const result = [];
  for (let offset = 0; ; offset += PAGE_SIZE) {
    const { data, error } = await client.from(table).select(columns).order(orderBy).range(offset, offset + PAGE_SIZE - 1);
    if (error) throw error;
    result.push(...data);
    if (data.length < PAGE_SIZE) return result;
  }
}

async function objects(prefix = "") {
  const result = [];
  for (let offset = 0; ; offset += PAGE_SIZE) {
    const { data, error } = await client.storage.from("receipts").list(prefix, {
      limit: PAGE_SIZE, offset, sortBy: { column: "name", order: "asc" },
    });
    if (error) throw error;
    for (const object of data) {
      const name = prefix ? `${prefix}/${object.name}` : object.name;
      if (!object.id) result.push(...await objects(name));
      else result.push({ name, size: Number(object.metadata?.size ?? 0), created_at: object.created_at });
    }
    if (data.length < PAGE_SIZE) return result;
  }
}

const files = await objects();
const references = collectReferences({
  transactions: await rows("transactions", "id, receipt_url"),
  subsidyItems: await rows("subsidy_items", "id, receipt_url, evidence_url"),
  filings: await rows("subsidy_item_filings", "id, receipt_paths, snapshot"),
});
const auditReferences = new Set((await rows("audit_logs", "id, old_data, new_data")).flatMap(auditReceiptNames));
const claims = new Set((await rows("receipt_cleanup_claims", "path", "path")).map((claim) => claim.path));
const intents = await rows("receipt_upload_intents", "path, created_at, verified_at, deleted_at", "path");

const { referenced, orphans, dangling } = classifyReceipts({ files, references, auditReferences, claims, intents });
const bytes = (items) => items.reduce((sum, file) => sum + file.size, 0);
console.log(`objects=${files.length} bytes=${bytes(files)} distinct_references=${referenced.size}`);
console.log(`orphans=${orphans.length} bytes=${bytes(orphans)}`);
// Per-object lines: classification, name, size, created_at, claim, intent state.
for (const classification of ["in_audit_log", "never_referenced"]) {
  const matches = orphans.filter((file) => file.audit === classification);
  console.log(`${classification}: count=${matches.length} bytes=${bytes(matches)}`);
  for (const file of matches) {
    console.log(`${classification}\t${file.name}\t${file.size}\t${file.created_at}\t${file.claim}\t${file.intentState}`);
  }
}
for (const claim of ["claimed", "unclaimed"]) {
  const matches = orphans.filter((file) => file.claim === claim);
  console.log(`cleanup_claim=${claim}: count=${matches.length} bytes=${bytes(matches)}`);
}
for (const state of INTENT_STATES) {
  const matches = orphans.filter((file) => file.intentState === state);
  console.log(`intent_state=${state}: count=${matches.length} bytes=${bytes(matches)}`);
}
console.log(`dangling_references: count=${dangling.length}`);
for (const reference of dangling) console.log(`dangling\t${reference.source}\t${reference.id}\t${reference.name}`);
