import { createServerClient } from "@supabase/ssr";
import { type NextRequest, NextResponse } from "next/server";
import {
  CSP_HEADER,
  NONCE_HEADER,
  buildContentSecurityPolicy,
  createNonce,
  cspEnvironmentFromProcess,
} from "@/lib/csp";
import {
  PASSWORD_CHANGE_PATH,
  TEMP_PASSWORD_EXPIRED_REASON,
  evaluatePasswordChangeState,
  isPasswordChangeAllowedPath,
} from "@/lib/password-policy";

const PUBLIC_PATHS = ["/login", "/api", "/_next", "/favicon.ico"];
const EXPIRED_PASSWORD_NOTICE_COOKIE = "temp_password_expired_notice";
const EXPIRED_PASSWORD_NOTICE_SECONDS = 30;
const STATIC_EXTENSIONS =
  /\.(svg|png|jpg|jpeg|gif|webp|ico|css|js|woff|woff2|ttf|eot)$/;

function matchesPath(pathname: string, base: string): boolean {
  return pathname === base || pathname.startsWith(`${base}/`);
}

function isPublicPath(pathname: string): boolean {
  return PUBLIC_PATHS.some((public_path) => matchesPath(pathname, public_path));
}

// パスワード変更が必要なユーザーでも通すパス（変更画面と Next.js の内部パス）
function isReachableDuringPasswordChange(pathname: string): boolean {
  return (
    isPasswordChangeAllowedPath(pathname) ||
    matchesPath(pathname, "/_next") ||
    pathname === "/favicon.ico"
  );
}

// getUser()/signOut() が更新・削除した認証 Cookie をリダイレクト等の応答にも引き継ぐ
function withAuthCookies(
  target: NextResponse,
  source: NextResponse,
): NextResponse {
  source.cookies.getAll().forEach((cookie) => target.cookies.set(cookie));
  return target;
}

// Supabase の認証 Cookie（sb-<ref>-auth-token とその分割チャンク）を削除する
function clearAuthCookies(request: NextRequest, response: NextResponse): void {
  request.cookies
    .getAll()
    .filter(({ name }) => name.startsWith("sb-") && name.includes("-auth-token"))
    .forEach(({ name }) => response.cookies.delete(name));
}

function markExpiredPasswordNotice(
  request: NextRequest,
  response: NextResponse,
): void {
  response.cookies.set(EXPIRED_PASSWORD_NOTICE_COOKIE, "1", {
    httpOnly: true,
    maxAge: EXPIRED_PASSWORD_NOTICE_SECONDS,
    path: "/",
    sameSite: "lax",
    secure: request.nextUrl.protocol === "https:",
  });
}

function redirectTo(
  request: NextRequest,
  pathname: string,
  source: NextResponse,
  search = "",
): NextResponse {
  const url = request.nextUrl.clone();
  url.pathname = pathname;
  url.search = search;
  return withAuthCookies(NextResponse.redirect(url), source);
}

export async function proxy(request: NextRequest): Promise<NextResponse> {
  if (STATIC_EXTENSIONS.test(request.nextUrl.pathname)) {
    return NextResponse.next();
  }

  // Next.js reads the nonce from the request's CSP header while rendering and
  // puts it on its scripts; x-nonce lets Server Components pass it to others.
  const nonce = createNonce();
  const contentSecurityPolicy = buildContentSecurityPolicy(
    nonce,
    cspEnvironmentFromProcess(),
  );
  const forward = (): NextResponse => {
    // Copy the headers at call time, so cookies set on the request are included.
    const headers = new Headers(request.headers);
    headers.set(NONCE_HEADER, nonce);
    headers.set(CSP_HEADER, contentSecurityPolicy);
    return NextResponse.next({ request: { headers } });
  };

  const response = await route(request, forward);
  response.headers.set(CSP_HEADER, contentSecurityPolicy);
  return response;
}

async function route(
  request: NextRequest,
  forward: () => NextResponse,
): Promise<NextResponse> {
  const { pathname } = request.nextUrl;

  let response = forward();

  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll();
        },
        setAll(cookiesToSet, headers) {
          cookiesToSet.forEach(({ name, value }) => request.cookies.set(name, value));
          response = forward();
          cookiesToSet.forEach(({ name, value, options }) =>
            response.cookies.set(name, value, options),
          );
          Object.entries(headers).forEach(([name, value]) =>
            response.headers.set(name, value),
          );
        },
      },
    },
  );

  const {
    data: { user },
  } = await supabase.auth.getUser();

  // app_metadata は getUser()（Auth サーバーへの問い合わせ）で取得した最新値を見る。
  // JWT のクレームは発行時点のままなので判定に使わない。
  const passwordState = user
    ? evaluatePasswordChangeState(user.app_metadata, new Date())
    : null;

  if (passwordState?.status === "expired") {
    // 期限切れの一時パスワードによるセッションは破棄してログイン画面へ戻す
    const { error: signOutError } = await supabase.auth.signOut();
    if (signOutError) {
      // signOut が失敗すると Cookie が残るため、認証 Cookie を直接削除する
      console.error("[proxy] signOut for expired password failed:", signOutError);
      clearAuthCookies(request, response);
    }
    // 並行リクエストが signOut 後に届いても、期限切れ理由をログイン画面に残す
    markExpiredPasswordNotice(request, response);
    if (matchesPath(pathname, "/api")) {
      return withAuthCookies(
        NextResponse.json({ error: "Unauthorized" }, { status: 401 }),
        response,
      );
    }
    if (
      pathname === "/login" &&
      request.nextUrl.searchParams.get("reason") === TEMP_PASSWORD_EXPIRED_REASON
    ) {
      return response;
    }
    return redirectTo(
      request,
      "/login",
      response,
      `?reason=${TEMP_PASSWORD_EXPIRED_REASON}`,
    );
  }

  const hasExpiredPasswordNotice =
    request.cookies.get(EXPIRED_PASSWORD_NOTICE_COOKIE)?.value === "1";

  if (user && hasExpiredPasswordNotice) {
    response.cookies.set(EXPIRED_PASSWORD_NOTICE_COOKIE, "", {
      expires: new Date(0),
      httpOnly: true,
      maxAge: 0,
      path: "/",
      sameSite: "lax",
      secure: request.nextUrl.protocol === "https:",
    });
  }

  if (
    !user &&
    hasExpiredPasswordNotice &&
    pathname === "/login" &&
    request.method === "GET" &&
    request.nextUrl.searchParams.get("reason") !== TEMP_PASSWORD_EXPIRED_REASON
  ) {
    return redirectTo(
      request,
      "/login",
      response,
      `?reason=${TEMP_PASSWORD_EXPIRED_REASON}`,
    );
  }

  const mustChangePassword = passwordState?.status === "must_change";

  if (user && pathname === "/login") {
    return redirectTo(
      request,
      mustChangePassword ? PASSWORD_CHANGE_PATH : "/",
      response,
    );
  }

  if (mustChangePassword && !isReachableDuringPasswordChange(pathname)) {
    if (matchesPath(pathname, "/api")) {
      return withAuthCookies(
        NextResponse.json({ error: "Password change required" }, { status: 403 }),
        response,
      );
    }
    return redirectTo(request, PASSWORD_CHANGE_PATH, response);
  }

  if (!user && !isPublicPath(pathname)) {
    return redirectTo(
      request,
      "/login",
      response,
      hasExpiredPasswordNotice ? `?reason=${TEMP_PASSWORD_EXPIRED_REASON}` : "",
    );
  }

  return response;
}

export const config = {
  matcher: [
    /*
     * Match all request paths except:
     * - _next/static (static files)
     * - _next/image (image optimization files)
     * - favicon.ico (favicon file)
     */
    "/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp|ico)$).*)",
  ],
};
