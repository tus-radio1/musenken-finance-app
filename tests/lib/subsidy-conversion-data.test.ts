import { describe, expect, it } from "vitest";
import type { AuthContext } from "@/lib/auth/types";
import { readSubsidyConversionInventory } from "@/lib/subsidy-conversion-data";
import { createSupabaseMock } from "../helpers/supabase-mock";

describe("subsidy conversion inventory", () => {
  it("returns null on RPC errors and malformed inventory rather than an empty list", async () => {
    const failed = createSupabaseMock(() => ({ error: { message: "read failed" } }));
    const failedAuth = { supabase: failed.client } as unknown as AuthContext;
    expect(await readSubsidyConversionInventory(failedAuth)).toBeNull();

    const malformed = createSupabaseMock(() => ({ data: { items: [] } }));
    const malformedAuth = { supabase: malformed.client } as unknown as AuthContext;
    expect(await readSubsidyConversionInventory(malformedAuth)).toBeNull();
  });
});
