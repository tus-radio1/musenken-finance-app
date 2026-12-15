import { beforeEach, describe, expect, it } from "vitest";
import {
  CLEANUP_MAX_BATCHES, cleanupSucceeded, describeError, formatCleanupSummary, parseCleanupArgs,
  runReceiptCleanup,
} from "@/lib/receipt-cleanup.mjs";

const OWNER = "11111111-1111-4111-8111-111111111111";
const NOW = new Date("2026-12-16T00:00:00.000Z");

type Candidate = { path: string; owner_id: string; created_at: string; verified_at: string | null; claimed: boolean };
type Err = { code?: string; message?: string } | null;

function candidate(n: number, overrides: Partial<Candidate> = {}): Candidate {
  return {
    path: `${OWNER}/file-${n}.png`, owner_id: OWNER, created_at: "2026-12-14T00:00:00.000Z",
    verified_at: "2026-12-14T00:01:00.000Z", claimed: false, ...overrides,
  };
}

type Calls = {
  list: { p_min_age: string; p_limit: number }[];
  claim: { p_path: string; p_owner_id: string }[];
  remove: string[][];
  updates: { values: Record<string, unknown>; path: string; guard: string }[];
};

/** A fake service-role client. `pending` is what the list RPC returns call by call. */
function fakeClient(options: {
  pages?: Candidate[][];
  listError?: Err;
  claimResult?: (path: string) => { data?: boolean; error?: Err };
  removeError?: (path: string) => Err;
  updateError?: Err;
}) {
  const calls: Calls = { list: [], claim: [], remove: [], updates: [] };
  const pages = [...(options.pages ?? [])];
  const client = {
    rpc: async (name: string, args: Record<string, unknown>) => {
      if (name === "list_receipt_cleanup_candidates") {
        calls.list.push(args as Calls["list"][number]);
        if (options.listError) return { data: null, error: options.listError };
        return { data: pages.shift() ?? [], error: null };
      }
      calls.claim.push(args as Calls["claim"][number]);
      const result = options.claimResult?.(args.p_path as string) ?? { data: true };
      return { data: result.data ?? null, error: result.error ?? null };
    },
    storage: {
      from: (bucket: string) => {
        expect(bucket).toBe("receipts");
        return {
          remove: async (paths: string[]) => {
            calls.remove.push(paths);
            return { data: [], error: options.removeError?.(paths[0]) ?? null };
          },
        };
      },
    },
    from: (table: string) => {
      expect(table).toBe("receipt_upload_intents");
      return {
        update: (values: Record<string, unknown>) => ({
          eq: (column: string, path: string) => {
            expect(column).toBe("path");
            return {
              is: async (guardColumn: string, guardValue: null) => {
                calls.updates.push({ values, path, guard: `${guardColumn}=${guardValue}` });
                return { error: options.updateError ?? null };
              },
            };
          },
        }),
      };
    },
  };
  return { client, calls };
}

const run = (client: unknown, options: Record<string, unknown> = {}) =>
  runReceiptCleanup(client, { now: () => NOW, ...options });

let allOutput: string;
beforeEach(() => { allOutput = ""; });

describe("runReceiptCleanup dry-run", () => {
  it("counts verified, never-verified, and already-claimed candidates without any mutation", async () => {
    const { client, calls } = fakeClient({ pages: [[
      candidate(1), candidate(2, { verified_at: null }), candidate(3, { claimed: true }),
    ]] });

    const summary = await run(client);
    allOutput = formatCleanupSummary(summary);

    expect(summary).toMatchObject({
      mode: "dry-run", batches: 1, candidates: 3, verified: 2, neverVerified: 1, alreadyClaimed: 1,
      deleted: 0, retained: 0, failed: 0, errors: [],
    });
    expect(calls.list).toEqual([{ p_min_age: "24 hours", p_limit: 500 }]);
    expect(calls.claim).toEqual([]);
    expect(calls.remove).toEqual([]);
    expect(calls.updates).toEqual([]);
    expect(allOutput).toBe(
      "receipt-cleanup mode=dry-run batches=1 candidates=3 verified=2 never_verified=1 already_claimed=1 errors=0",
    );
    expect(allOutput).not.toContain(OWNER);
    expect(cleanupSucceeded(summary)).toBe(true);
  });

  it("looks at one batch only even when the batch is full", async () => {
    const full = Array.from({ length: 3 }, (_, i) => candidate(i));
    const { client, calls } = fakeClient({ pages: [full, [candidate(9)]] });

    const summary = await run(client, { batchSize: 3 });

    expect(summary.batches).toBe(1);
    expect(summary.candidates).toBe(3);
    expect(calls.list).toHaveLength(1);
  });

  it("reports an empty queue", async () => {
    const { client } = fakeClient({ pages: [[]] });
    const summary = await run(client);
    expect(summary).toMatchObject({ candidates: 0, verified: 0, neverVerified: 0 });
    expect(cleanupSucceeded(summary)).toBe(true);
  });
});

describe("runReceiptCleanup apply", () => {
  it("claims, removes the object, then retires the intent, in that order", async () => {
    const order: string[] = [];
    const { client, calls } = fakeClient({ pages: [[candidate(1)]] });
    const rpc = client.rpc;
    client.rpc = async (name, args) => { order.push(name); return rpc(name, args); };
    const remove = client.storage.from;
    client.storage.from = (bucket) => {
      const real = remove(bucket);
      return { remove: async (paths) => { order.push("remove"); return real.remove(paths); } };
    };

    const summary = await run(client, { apply: true });

    expect(order).toEqual(["list_receipt_cleanup_candidates", "claim_receipt_cleanup", "remove"]);
    expect(calls.claim).toEqual([{ p_path: `${OWNER}/file-1.png`, p_owner_id: OWNER }]);
    expect(calls.remove).toEqual([[`${OWNER}/file-1.png`]]);
    expect(calls.updates).toEqual([{
      values: { deleted_at: "2026-12-16T00:00:00.000Z" }, path: `${OWNER}/file-1.png`, guard: "deleted_at=null",
    }]);
    expect(summary).toMatchObject({ mode: "apply", deleted: 1, retained: 0, failed: 0, capped: false });
    expect(cleanupSucceeded(summary)).toBe(true);
    expect(formatCleanupSummary(summary)).toBe(
      "receipt-cleanup mode=apply batches=1 candidates=1 verified=1 never_verified=0 already_claimed=0 deleted=1 retained=0 failed=0 capped=false errors=0",
    );
  });

  it("deletes never-verified and already-claimed candidates too (verified_at is null-safe)", async () => {
    const { client, calls } = fakeClient({ pages: [[
      candidate(1, { verified_at: null }), candidate(2, { claimed: true }),
    ]] });

    const summary = await run(client, { apply: true });

    expect(summary).toMatchObject({ deleted: 2, neverVerified: 1, alreadyClaimed: 1 });
    expect(calls.remove).toHaveLength(2);
  });

  it("keeps a path whose claim is refused: retained, no removal, no intent update", async () => {
    const { client, calls } = fakeClient({
      pages: [[candidate(1), candidate(2)]],
      claimResult: (path) => ({ data: !path.endsWith("file-1.png") }),
    });

    const summary = await run(client, { apply: true });

    expect(summary).toMatchObject({ retained: 1, deleted: 1, failed: 0 });
    expect(calls.remove).toEqual([[`${OWNER}/file-2.png`]]);
    expect(calls.updates.map((u) => u.path)).toEqual([`${OWNER}/file-2.png`]);
    expect(cleanupSucceeded(summary)).toBe(true);
  });

  it("treats a failed Storage removal as failed, leaves the intent alone, and still handles the rest", async () => {
    const { client, calls } = fakeClient({
      pages: [[candidate(1), candidate(2)]],
      removeError: (path) => (path.endsWith("file-1.png") ? { message: `boom ${path}` } : null),
    });

    const summary = await run(client, { apply: true });

    expect(summary).toMatchObject({ failed: 1, deleted: 1 });
    expect(calls.updates.map((u) => u.path)).toEqual([`${OWNER}/file-2.png`]);
    expect(cleanupSucceeded(summary)).toBe(false);
    expect(summary.errors).toHaveLength(1);
    expect(summary.errors[0]).not.toContain(OWNER);
    expect(summary.errors[0]).not.toContain("file-1");
  });

  it("counts a claim RPC error as failed and does not remove the object", async () => {
    const { client, calls } = fakeClient({
      pages: [[candidate(1)]],
      claimResult: () => ({ error: { code: "23503", message: "violates foreign key" } }),
    });

    const summary = await run(client, { apply: true });

    expect(summary).toMatchObject({ failed: 1, deleted: 0 });
    expect(calls.remove).toEqual([]);
    expect(summary.errors[0]).toContain("23503");
    expect(cleanupSucceeded(summary)).toBe(false);
  });

  it("counts an intent update error as failed so the next run retries", async () => {
    const { client } = fakeClient({ pages: [[candidate(1)]], updateError: { code: "42501", message: "denied" } });

    const summary = await run(client, { apply: true });

    expect(summary).toMatchObject({ failed: 1, deleted: 0 });
    expect(cleanupSucceeded(summary)).toBe(false);
  });

  it("fails loudly when the list call errors, and touches nothing", async () => {
    const { client, calls } = fakeClient({ listError: { code: "42883", message: "function does not exist" } });

    const summary = await run(client, { apply: true });

    expect(summary.errors).toHaveLength(1);
    expect(summary.errors[0]).toContain("list_receipt_cleanup_candidates failed: 42883");
    expect(calls.claim).toEqual([]);
    expect(calls.remove).toEqual([]);
    expect(cleanupSucceeded(summary)).toBe(false);
  });

  it("fails loudly when the list call returns no array", async () => {
    const { client } = fakeClient({});
    client.rpc = async () => ({ data: null, error: null });
    const summary = await run(client, { apply: true });
    expect(cleanupSucceeded(summary)).toBe(false);
  });

  it("stops after a short batch", async () => {
    const { client, calls } = fakeClient({ pages: [
      [candidate(1), candidate(2)], [candidate(3)], [candidate(4)],
    ] });

    const summary = await run(client, { apply: true, batchSize: 2 });

    // Full batch of 2, then a short batch of 1: two list calls, three deletions.
    expect(calls.list).toHaveLength(2);
    expect(summary).toMatchObject({ batches: 2, deleted: 3, capped: false });
  });

  it("stops at the batch cap and reports it", async () => {
    let n = 0;
    const pages = Array.from({ length: CLEANUP_MAX_BATCHES + 3 }, () => [candidate(n++), candidate(n++)]);
    const { client, calls } = fakeClient({ pages });

    const summary = await run(client, { apply: true, batchSize: 2 });

    expect(calls.list).toHaveLength(CLEANUP_MAX_BATCHES);
    expect(summary).toMatchObject({ batches: CLEANUP_MAX_BATCHES, capped: true, deleted: CLEANUP_MAX_BATCHES * 2 });
    expect(cleanupSucceeded(summary)).toBe(true);
  });

  it("does not handle a path twice when a failed path is listed again, and ends when nothing is new", async () => {
    const stuck = [candidate(1), candidate(2)];
    const { client, calls } = fakeClient({
      pages: [stuck, stuck, stuck],
      removeError: () => ({ message: "down" }),
    });

    const summary = await run(client, { apply: true, batchSize: 2 });

    expect(calls.remove).toHaveLength(2);
    expect(calls.list).toHaveLength(2);
    expect(summary).toMatchObject({ failed: 2, candidates: 2, capped: false });
  });
});

describe("helpers", () => {
  it("parses --apply and rejects anything else", () => {
    expect(parseCleanupArgs([])).toEqual({ apply: false });
    expect(parseCleanupArgs(["--apply"])).toEqual({ apply: true });
    expect(() => parseCleanupArgs(["--force"])).toThrow(/Unknown argument/);
  });

  it("masks user ids and object paths in error text", () => {
    const text = describeError({ code: "X", message: `bad ${OWNER}/file-1.png for ${OWNER}` });
    expect(text).toBe("X: bad <path> for <id>");
    expect(describeError(null)).toBe("unknown error");
    expect(describeError({ name: "StorageApiError" })).toBe("StorageApiError");
  });
});
