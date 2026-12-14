"use client";

import { SpeedInsights } from "@vercel/speed-insights/next";
import { dropQueryAndHash } from "@/lib/speed-insights";

// A client component so the beforeSend function can be passed to the package.
export function AppSpeedInsights() {
  return <SpeedInsights beforeSend={dropQueryAndHash} />;
}
