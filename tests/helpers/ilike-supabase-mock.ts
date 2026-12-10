/**
 * createSupabaseMock の chain には `ilike` がないため、記録つきで足す。
 * 共有のモックを触らず、このテスト群だけで使う。
 */

import { vi } from "vitest";
import { createSupabaseMock, type QueryResolver } from "./supabase-mock";

export function createIlikeSupabaseMock(resolve: QueryResolver) {
  const db = createSupabaseMock(resolve);
  const originalFrom = db.client.from;
  db.client.from = vi.fn((table: string) => {
    const builder = originalFrom(table) as Record<string, unknown>;
    const call = db.calls[db.calls.length - 1];
    builder.ilike = (...args: unknown[]) => {
      call.filters.push({ method: "ilike", args });
      return builder;
    };
    return builder;
  }) as unknown as typeof db.client.from;
  return db;
}
