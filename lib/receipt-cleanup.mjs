/**
 * Daily cleanup of unattached receipt uploads (Issue #183).
 *
 * The runner never decides what is deletable on its own:
 *   - public.list_receipt_cleanup_candidates picks intent-tracked uploads that
 *     are at least 24 hours old and unreferenced (a pre-filter);
 *   - public.claim_receipt_cleanup is the authoritative, locked re-check and
 *     leaves a permanent tombstone;
 *   - only then is the object removed through the Storage API (SQL cannot
 *     delete Storage objects) and the intent retired with deleted_at.
 * Legacy uploads without an intent are never listed, so they stay report-only.
 *
 * Output is counts only: object paths and user ids must not reach Actions logs.
 */

/** Retention for unattached uploads. The database enforces the same floor. */
export const CLEANUP_MIN_AGE = "24 hours";
export const CLEANUP_MIN_AGE_MS = 24 * 60 * 60 * 1000;
/** Rows per list call. The database caps a call at 500 as well. */
export const CLEANUP_BATCH_SIZE = 500;
/** Safety cap on batches per apply run (5,000 uploads a day). */
export const CLEANUP_MAX_BATCHES = 10;

const UUID_PATTERN = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
const PATH_PATTERN = /[A-Za-z0-9._-]+\/[A-Za-z0-9._/-]+/g;

/**
 * Error text that is safe to print: code and message with user ids and
 * object paths masked.
 * @param {unknown} error
 * @returns {string}
 */
export function describeError(error) {
  if (!error || typeof error !== "object") return "unknown error";
  const { code, name, message } = /** @type {Record<string, unknown>} */ (error);
  const label = String(code || name || "error");
  const text = typeof message === "string" ? message : "";
  const masked = text.replace(PATH_PATTERN, "<path>").replace(UUID_PATTERN, "<id>").slice(0, 200);
  return masked ? `${label}: ${masked}` : label;
}

/**
 * @param {string[]} argv arguments after the script name
 * @returns {{ apply: boolean }}
 */
export function parseCleanupArgs(argv) {
  let apply = false;
  for (const arg of argv) {
    if (arg === "--apply") apply = true;
    else throw new Error(`Unknown argument: ${arg} (only --apply is supported)`);
  }
  return { apply };
}

/**
 * @typedef {{ path: string, owner_id: string, created_at: string, verified_at: string | null, claimed: boolean }} CleanupCandidate
 * @typedef {{
 *   mode: "dry-run" | "apply", batches: number, candidates: number,
 *   verified: number, neverVerified: number, alreadyClaimed: number,
 *   deleted: number, retained: number, failed: number, capped: boolean,
 *   errors: string[],
 * }} CleanupSummary
 */

/**
 * @param {any} client Supabase client with the service role
 * @param {{ apply?: boolean, batchSize?: number, maxBatches?: number, now?: () => Date }} [options]
 * @returns {Promise<CleanupSummary>}
 */
export async function runReceiptCleanup(client, options = {}) {
  const apply = options.apply === true;
  const batchSize = options.batchSize ?? CLEANUP_BATCH_SIZE;
  const maxBatches = options.maxBatches ?? CLEANUP_MAX_BATCHES;
  const now = options.now ?? (() => new Date());

  /** @type {CleanupSummary} */
  const summary = {
    mode: apply ? "apply" : "dry-run", batches: 0, candidates: 0,
    verified: 0, neverVerified: 0, alreadyClaimed: 0,
    deleted: 0, retained: 0, failed: 0, capped: false, errors: [],
  };
  // Failed or retained paths stay listed (their intent is untouched), so a path
  // is handled once per run and a batch with nothing new ends the run.
  const seen = new Set();

  while (summary.batches < maxBatches) {
    const { data, error } = await client.rpc("list_receipt_cleanup_candidates", {
      p_min_age: CLEANUP_MIN_AGE, p_limit: batchSize,
    });
    if (error || !Array.isArray(data)) {
      summary.errors.push(`list_receipt_cleanup_candidates failed: ${describeError(error)}`);
      return summary;
    }
    summary.batches += 1;
    /** @type {CleanupCandidate[]} */
    const fresh = data.filter((row) => !seen.has(row.path));
    for (const row of fresh) {
      seen.add(row.path);
      summary.candidates += 1;
      // verified_at is nullable even though the generated types say otherwise.
      if (row.verified_at) summary.verified += 1;
      else summary.neverVerified += 1;
      if (row.claimed) summary.alreadyClaimed += 1;
    }

    if (apply) {
      for (const row of fresh) await cleanUpCandidate(client, row, summary, now);
    }
    // Dry-run looks at one batch: nothing changes, so another call would only
    // repeat it. Apply stops on a short batch or when nothing new came back.
    if (!apply || data.length < batchSize || fresh.length === 0) return summary;
  }
  summary.capped = true;
  return summary;
}

/**
 * @param {any} client
 * @param {CleanupCandidate} row
 * @param {CleanupSummary} summary
 * @param {() => Date} now
 */
async function cleanUpCandidate(client, row, summary, now) {
  const claim = await client.rpc("claim_receipt_cleanup", { p_path: row.path, p_owner_id: row.owner_id });
  if (claim.error) {
    summary.failed += 1;
    summary.errors.push(`claim_receipt_cleanup failed: ${describeError(claim.error)}`);
    return;
  }
  if (claim.data !== true) {
    // The path became referenced after listing: keep it.
    summary.retained += 1;
    return;
  }
  // A missing object is not an error: remove() succeeds with no entries.
  const removal = await client.storage.from("receipts").remove([row.path]);
  if (removal.error) {
    summary.failed += 1;
    summary.errors.push(`storage remove failed: ${describeError(removal.error)}`);
    return;
  }
  const retire = await client.from("receipt_upload_intents")
    .update({ deleted_at: now().toISOString() })
    .eq("path", row.path)
    .is("deleted_at", null);
  if (retire.error) {
    // The object is gone. The next run claims again (idempotent) and retries.
    summary.failed += 1;
    summary.errors.push(`intent update failed: ${describeError(retire.error)}`);
    return;
  }
  summary.deleted += 1;
}

/**
 * One line of counts. No paths, no user ids.
 * @param {CleanupSummary} summary
 * @returns {string}
 */
export function formatCleanupSummary(summary) {
  const common = `batches=${summary.batches} candidates=${summary.candidates} verified=${summary.verified} never_verified=${summary.neverVerified} already_claimed=${summary.alreadyClaimed}`;
  if (summary.mode === "dry-run") {
    return `receipt-cleanup mode=dry-run ${common} errors=${summary.errors.length}`;
  }
  return `receipt-cleanup mode=apply ${common} deleted=${summary.deleted} retained=${summary.retained} failed=${summary.failed} capped=${summary.capped} errors=${summary.errors.length}`;
}

/** @param {CleanupSummary} summary */
export function cleanupSucceeded(summary) {
  return summary.failed === 0 && summary.errors.length === 0;
}
