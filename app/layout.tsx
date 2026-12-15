import type { Metadata } from "next";
import { Geist, Geist_Mono, Noto_Sans_JP } from "next/font/google";
import { headers } from "next/headers";
import "./globals.css";
import { Toaster } from "@/components/ui/sonner";
import { ThemeProvider } from "@/components/theme-provider";
import { AppSpeedInsights } from "@/components/speed-insights";
import { NONCE_HEADER } from "@/lib/csp";
import { isSpeedInsightsEnabled } from "@/lib/speed-insights";

const geistSans = Geist({
  variable: "--font-geist-sans",
  subsets: ["latin"],
});

const geistMono = Geist_Mono({
  variable: "--font-geist-mono",
  subsets: ["latin"],
});

// Geist has no Japanese glyphs, so Japanese text falls back to this face (see
// --font-sans in globals.css). Google serves it as many small unicode-range
// slices and the browser fetches only the slices a page uses. next/font
// cannot preload a Japanese subset, so nothing is preloaded and `swap` shows
// the system font until a slice arrives.
const notoSansJp = Noto_Sans_JP({
  variable: "--font-noto-sans-jp",
  preload: false,
  display: "swap",
});

export const metadata: Metadata = {
  title: "無線研会計班",
  description: "無線研究部 会計管理システム",
};

export default async function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  // proxy.ts sets a fresh nonce per request. Reading the request headers also
  // keeps every page dynamically rendered, which a nonce-based CSP requires.
  const nonce = (await headers()).get(NONCE_HEADER) ?? undefined;

  return (
    // The font variables go on <html>: Tailwind's preflight resolves
    // --default-font-family (--font-sans) there, and an undefined variable
    // makes it fall back to the system font stack.
    <html
      lang="ja"
      className={`${geistSans.variable} ${geistMono.variable} ${notoSansJp.variable}`}
      suppressHydrationWarning
    >
      <body className="antialiased">
        <ThemeProvider
          attribute="class"
          defaultTheme="system"
          enableSystem
          disableTransitionOnChange
          nonce={nonce}
        >
          {children}
          <Toaster />
        </ThemeProvider>
        {isSpeedInsightsEnabled() ? <AppSpeedInsights /> : null}
      </body>
    </html>
  );
}
