// Content Security Policy built per request by proxy.ts.
//
// Scripts are allowed by a per-request nonce plus 'strict-dynamic': Next.js
// reads the nonce from the request's Content-Security-Policy header and puts it
// on its own scripts, and scripts those load are trusted transitively. Neither
// 'unsafe-inline' nor 'unsafe-eval' is allowed for scripts outside development;
// React needs 'unsafe-eval' in development only, to rebuild server error stacks.
//
// Styles keep 'unsafe-inline': Radix UI and sonner set inline style attributes,
// which a nonce cannot cover, and adding a nonce to style-src would make
// browsers ignore 'unsafe-inline'.

export const CSP_HEADER = "Content-Security-Policy";
export const NONCE_HEADER = "x-nonce";

// Fixed local Supabase API origin (supabase/config.toml), allowed in development.
const LOCAL_SUPABASE_ORIGIN = "http://127.0.0.1:54321";

export type CspEnvironment = {
  isProduction: boolean;
  isVercelDeployment: boolean;
  supabaseUrl?: string;
  sentryDsn?: string;
};

export function cspEnvironmentFromProcess(): CspEnvironment {
  return {
    isProduction: process.env.NODE_ENV === "production",
    isVercelDeployment: process.env.VERCEL === "1",
    supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
    sentryDsn: process.env.NEXT_PUBLIC_SENTRY_DSN,
  };
}

// 128 random bits, base64-encoded, fresh for every request.
export function createNonce(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  return btoa(String.fromCharCode(...bytes));
}

function originOf(value: string | undefined): string {
  if (!value) return "";
  try {
    return new URL(value).origin;
  } catch {
    return "";
  }
}

// Realtime WebSocket origin of a Supabase stack served over plain http (the
// local stack E2E and development use). An https project is already covered by
// wss://*.supabase.co, so this adds nothing for it.
function insecureRealtimeOriginOf(supabaseUrl: string | undefined): string {
  const origin = originOf(supabaseUrl);
  return origin.startsWith("http://") ? `ws://${origin.slice("http://".length)}` : "";
}

// Sentry ingest origin derived from the DSN (no tunnel route). Empty for
// anything that is not an https URL. `URL.origin` drops the public key
// (userinfo) and the project path.
function sentryOriginOf(dsn: string | undefined): string {
  if (!dsn) return "";
  try {
    const url = new URL(dsn);
    return url.protocol === "https:" ? url.origin : "";
  } catch {
    return "";
  }
}

function directive(name: string, sources: string[]): string {
  return [name, ...sources.filter(Boolean)].join(" ");
}

export function buildContentSecurityPolicy(
  nonce: string,
  env: CspEnvironment,
): string {
  const isLocalDevelopment = !env.isVercelDeployment && !env.isProduction;
  return [
    "default-src 'self'",
    directive("script-src", [
      "'self'",
      `'nonce-${nonce}'`,
      "'strict-dynamic'",
      env.isProduction ? "" : "'unsafe-eval'",
      env.isVercelDeployment ? "https://vercel.live" : "",
    ]),
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob: https://*.supabase.co",
    "font-src 'self'",
    directive("connect-src", [
      "'self'",
      "https://*.supabase.co",
      "wss://*.supabase.co",
      isLocalDevelopment ? LOCAL_SUPABASE_ORIGIN : "",
      originOf(env.supabaseUrl),
      insecureRealtimeOriginOf(env.supabaseUrl),
      sentryOriginOf(env.sentryDsn),
    ]),
    "frame-ancestors 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "object-src 'none'",
  ].join("; ");
}
