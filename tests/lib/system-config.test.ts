import { beforeEach, expect, it, vi } from "vitest";
import { createAdminClient } from "@/utils/supabase/server";
import { isSubsidyPurchaseEnabled } from "@/lib/system-config";

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ unstable_cache: (fn: unknown) => fn }));
vi.mock("@/utils/supabase/server", () => ({ createAdminClient: vi.fn() }));

beforeEach(() => vi.clearAllMocks());

it("returns false when the system config query errors", async () => {
  const single = vi.fn().mockResolvedValue({ data: null, error: new Error("query failed") });
  const query = { select: vi.fn(() => query), eq: vi.fn(() => query), single };
  vi.mocked(createAdminClient).mockReturnValue({ from: vi.fn(() => query) } as never);

  await expect(isSubsidyPurchaseEnabled()).resolves.toBe(false);
});

it("fails closed when creating the admin client throws", async () => {
  vi.mocked(createAdminClient).mockImplementation(() => { throw new Error("client unavailable"); });

  await expect(isSubsidyPurchaseEnabled()).resolves.toBe(false);
});

it("fails closed when the flag query throws", async () => {
  const single = vi.fn().mockRejectedValue(new Error("query unavailable"));
  const query = { select: vi.fn(() => query), eq: vi.fn(() => query), single };
  vi.mocked(createAdminClient).mockReturnValue({ from: vi.fn(() => query) } as never);

  await expect(isSubsidyPurchaseEnabled()).resolves.toBe(false);
});

it("returns true only for an explicit true flag", async () => {
  const single = vi.fn().mockResolvedValue({ data: { value: "true" }, error: null });
  const query = { select: vi.fn(() => query), eq: vi.fn(() => query), single };
  vi.mocked(createAdminClient).mockReturnValue({ from: vi.fn(() => query) } as never);

  await expect(isSubsidyPurchaseEnabled()).resolves.toBe(true);
});
