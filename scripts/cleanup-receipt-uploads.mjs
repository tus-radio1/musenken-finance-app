// Deletes unattached receipt uploads 24 hours after issuance (Issue #183).
// Dry-run by default: it only counts. Pass --apply to claim, remove, and retire.
// Env: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY. Output is counts only.
import { createClient } from "@supabase/supabase-js";
import {
  cleanupSucceeded, formatCleanupSummary, parseCleanupArgs, runReceiptCleanup,
} from "../lib/receipt-cleanup.mjs";

let args;
try {
  args = parseCleanupArgs(process.argv.slice(2));
} catch (error) {
  console.error(error.message);
  process.exit(2);
}
const url = process.env.SUPABASE_URL;
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
if (!url || !key) {
  console.error("Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY");
  process.exit(2);
}

const client = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
const summary = await runReceiptCleanup(client, { apply: args.apply });
console.log(formatCleanupSummary(summary));
for (const message of summary.errors) console.error(message);
process.exit(cleanupSucceeded(summary) ? 0 : 1);
