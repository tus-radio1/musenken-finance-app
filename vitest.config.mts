import { defineConfig } from "vitest/config";
import path from "path";
import { fileURLToPath } from "url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

// Coverage floors are floor(measured %) - COVERAGE_MARGIN_PCT, measured on
// 2026-12-11 (Issue #74) with the include list below:
//   all files      statements 90.33  branches 84.26  functions 93.88  lines 92.56
//   lib/**         statements 92.49  branches 85.05  functions 95.28  lines 94.04
//   *actions.ts    statements 86.60  branches 82.72  functions 86.11  lines 90.21
// v8 coverage is deterministic, so the margin absorbs churn, not noise: 2 points
// is roughly 40 lib lines or 25 Server Action lines of new untested code. A
// 1-point margin fails on a single untested 25-line helper; a 5-point margin
// lets a whole Server Action test file be deleted unnoticed (~5 points of the
// Action group). Raise a floor with the tests that earn it; lower one only with
// a stated reason.
const COVERAGE_MARGIN_PCT = 2;

type CoverageFloors = {
  statements: number;
  branches: number;
  functions: number;
  lines: number;
};

function floorsFrom(measured: CoverageFloors): CoverageFloors {
  return {
    statements: Math.floor(measured.statements) - COVERAGE_MARGIN_PCT,
    branches: Math.floor(measured.branches) - COVERAGE_MARGIN_PCT,
    functions: Math.floor(measured.functions) - COVERAGE_MARGIN_PCT,
    lines: Math.floor(measured.lines) - COVERAGE_MARGIN_PCT,
  };
}

export default defineConfig({
  test: {
    include: ["tests/**/*.test.ts"],
    clearMocks: false,
    coverage: {
      provider: "v8",
      // "*actions.ts" matches every "use server" file, including the six named
      // "*-actions.ts" that "actions.ts" alone would miss.
      include: ["lib/**", "app/**/*actions.ts", "app/api/**/route.ts"],
      exclude: ["lib/database.types.ts"],
      // Per-glob entries do not inherit the top-level metrics, so all four are
      // set for each. The globs keep a drop in Server Actions from hiding behind
      // the larger lib/** pool; app/api/**/route.ts (27 lines, one line = 3.7
      // points) is covered by the global floor only.
      thresholds: {
        ...floorsFrom({ statements: 90.33, branches: 84.26, functions: 93.88, lines: 92.56 }),
        "lib/**": floorsFrom({ statements: 92.49, branches: 85.05, functions: 95.28, lines: 94.04 }),
        "app/**/*actions.ts": floorsFrom({ statements: 86.6, branches: 82.72, functions: 86.11, lines: 90.21 }),
      },
    },
  },
  resolve: {
    alias: {
      "@": path.resolve(__dirname, "."),
    },
  },
});
