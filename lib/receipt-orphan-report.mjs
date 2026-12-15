/**
 * Pure classification for scripts/report-orphan-receipts.mjs (Issue #183).
 * The script reads rows and Storage listings; this module decides what they
 * mean, so the rules are testable without a database.
 */
import { auditReceiptNames, receiptObjectName } from "./receipt-object-name.mjs";
import { CLEANUP_MIN_AGE_MS } from "./receipt-cleanup.mjs";

/** Intent states of an orphan, in report order. */
export const INTENT_STATES = [
  "pending_within_24h",
  "verified_unattached",
  "never_verified",
  "intent_deleted",
  "legacy_no_intent",
];

/**
 * @typedef {{ name: string, source: string, id: string }} Reference
 * @typedef {{ path: string, created_at: string, verified_at: string | null, deleted_at: string | null }} Intent
 */

/**
 * Every receipt reference held by live rows, soft-deleted rows, and filings.
 * Filing snapshots are walked like audit JSON, so a purchase receipt that only
 * survives inside `snapshot` still counts.
 * @param {{
 *   transactions: { id: string, receipt_url: string | null }[],
 *   subsidyItems: { id: string, receipt_url: string | null, evidence_url: string | null }[],
 *   filings: { id: string, receipt_paths: string[] | null, snapshot?: unknown }[],
 * }} rows
 * @returns {Reference[]}
 */
export function collectReferences({ transactions, subsidyItems, filings }) {
  /** @type {Reference[]} */
  const references = [];
  const add = (value, source, id) => {
    const name = receiptObjectName(value);
    if (name) references.push({ name, source, id: String(id) });
  };
  for (const row of transactions) add(row.receipt_url, "transactions.receipt_url", row.id);
  for (const row of subsidyItems) {
    add(row.receipt_url, "subsidy_items.receipt_url", row.id);
    add(row.evidence_url, "subsidy_items.evidence_url", row.id);
  }
  for (const row of filings) {
    for (const stored of row.receipt_paths ?? []) add(stored, "subsidy_item_filings.receipt_paths", row.id);
    for (const name of auditReceiptNames(row.snapshot)) {
      references.push({ name, source: "subsidy_item_filings.snapshot", id: String(row.id) });
    }
  }
  return references;
}

/**
 * @param {Intent | undefined} intent
 * @param {number} nowMs
 * @returns {string}
 */
export function intentState(intent, nowMs) {
  if (!intent) return "legacy_no_intent";
  if (intent.deleted_at) return "intent_deleted";
  if (nowMs - Date.parse(intent.created_at) < CLEANUP_MIN_AGE_MS) return "pending_within_24h";
  // verified_at is nullable.
  return intent.verified_at ? "verified_unattached" : "never_verified";
}

/**
 * @param {{
 *   files: { name: string, size: number, created_at: string }[],
 *   references: Reference[],
 *   auditReferences: Set<string>,
 *   claims: Set<string>,
 *   intents: Intent[],
 *   now?: Date,
 * }} input
 */
export function classifyReceipts({ files, references, auditReferences, claims, intents, now = new Date() }) {
  const referenced = new Set(references.map((reference) => reference.name));
  const objectNames = new Set(files.map((file) => file.name));
  const intentByPath = new Map(intents.map((intent) => [intent.path, intent]));
  const nowMs = now.getTime();

  const orphans = files
    .filter((file) => !referenced.has(file.name))
    .map((file) => ({
      ...file,
      audit: auditReferences.has(file.name) ? "in_audit_log" : "never_referenced",
      claim: claims.has(file.name) ? "claimed" : "unclaimed",
      intentState: intentState(intentByPath.get(file.name), nowMs),
    }));
  // Rows that point at objects that do not exist. Worth knowing before any
  // check that requires the object to exist.
  const dangling = references.filter((reference) => !objectNames.has(reference.name));
  return { referenced, orphans, dangling };
}
