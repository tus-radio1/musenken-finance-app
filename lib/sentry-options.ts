/**
 * Sentry の共通オプションと、送信前の個人情報スクラバー。
 *
 * 学籍番号やメールアドレスはエラー文言・URL・ブレッドクラムに紛れ込みうる。
 * `sendDefaultPii: false` だけでは任意の文字列は消えないため、送信するイベントは
 * 許可リスト方式で組み立て直し、残した文字列にはマスクをかける。
 */

import type { Breadcrumb, ErrorEvent } from "@sentry/nextjs";

const EMAIL_PATTERN = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g;
// 学籍番号は 7 桁の数字（lib/account.ts の /^\d{7}$/ と同じ形式）
const STUDENT_NUMBER_PATTERN = /\b\d{7}\b/g;
const BROWSER_SESSION_INTEGRATION = "BrowserSession";
const EMAIL_MASK = "[email]";
const STUDENT_NUMBER_MASK = "[student-number]";

/** contexts のうち残すもの。それ以外（trace, device, culture など）は落とす。 */
const KEPT_CONTEXT_KEYS = ["runtime", "os", "browser"] as const;

const IGNORED_ERRORS = [
  "ResizeObserver loop limit exceeded",
  "ResizeObserver loop completed with undelivered notifications",
  "AbortError",
];

export function maskSensitiveText(text: string): string {
  return text
    .replace(EMAIL_PATTERN, EMAIL_MASK)
    .replace(STUDENT_NUMBER_PATTERN, STUDENT_NUMBER_MASK);
}

/** 文字列・配列・オブジェクトを再帰的にたどり、含まれる文字列をすべてマスクする。 */
function maskDeep<T>(value: T): T {
  if (typeof value === "string") return maskSensitiveText(value) as T;
  if (Array.isArray(value)) return value.map(maskDeep) as T;
  if (value !== null && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([key, entry]) => [key, maskDeep(entry)]),
    ) as T;
  }
  return value;
}

function maskOptional(text: string | undefined): string | undefined {
  return text === undefined ? undefined : maskSensitiveText(text);
}

/** クエリ文字列・フラグメント・認証情報を除いた URL（origin + path）を返す。解釈できなければ undefined。 */
function stripUrl(rawUrl: string): string | undefined {
  try {
    const url = new URL(rawUrl);
    return maskSensitiveText(`${url.origin}${url.pathname}`);
  } catch {
    return undefined;
  }
}

type SentryEvent = ErrorEvent;
type SentryException = NonNullable<
  NonNullable<SentryEvent["exception"]>["values"]
>[number];
type SentryFrame = NonNullable<
  NonNullable<SentryException["stacktrace"]>["frames"]
>[number];

/** スタックフレームは位置情報だけ残す。変数値とソース抜粋（vars, *_context）は落とす。 */
function scrubFrame(frame: SentryFrame): SentryFrame {
  const kept: SentryFrame = {
    filename: frame.filename,
    abs_path: frame.abs_path,
    function: frame.function,
    module: frame.module,
    lineno: frame.lineno,
    colno: frame.colno,
    in_app: frame.in_app,
    debug_id: frame.debug_id,
  };
  return maskDeep(removeUndefined(kept));
}

function scrubException(exception: SentryException): SentryException {
  const frames = exception.stacktrace?.frames;
  return removeUndefined({
    type: maskOptional(exception.type),
    value: maskOptional(exception.value),
    module: maskOptional(exception.module),
    mechanism: exception.mechanism ? maskDeep(exception.mechanism) : undefined,
    stacktrace: frames ? { frames: frames.map(scrubFrame) } : undefined,
  });
}

function removeUndefined<T extends object>(value: T): T {
  return Object.fromEntries(
    Object.entries(value).filter(([, entry]) => entry !== undefined),
  ) as T;
}

function scrubContexts(
  contexts: SentryEvent["contexts"],
): SentryEvent["contexts"] {
  if (!contexts) return undefined;
  const kept = Object.fromEntries(
    KEPT_CONTEXT_KEYS.filter((key) => contexts[key] !== undefined).map((key) => [
      key,
      maskDeep(contexts[key]),
    ]),
  );
  return kept as SentryEvent["contexts"];
}

function scrubRequest(request: SentryEvent["request"]): SentryEvent["request"] {
  if (!request) return undefined;
  const url = request.url ? stripUrl(request.url) : undefined;
  const kept = removeUndefined({
    url,
    method: request.method,
  });
  return Object.keys(kept).length > 0 ? kept : undefined;
}

/** 画面操作とコンソール出力のパンくずは、本文に利用者の入力や画面上の文字列が入るため送らない。 */
function isDroppedBreadcrumbCategory(category: string | undefined): boolean {
  return category === "console" || Boolean(category?.startsWith("ui."));
}

/**
 * パンくずは「何が起きたか」の種類と時刻だけ残し、本文（message）と data は送らない。
 * message には、クリックした要素の title や aria-label（氏名など）、console の引数
 * （DB エラーの details に含まれる行の値など）が入りうる。これらはマスクでは防げない。
 */
export function scrubBreadcrumb(breadcrumb: Breadcrumb): Breadcrumb | null {
  if (isDroppedBreadcrumbCategory(breadcrumb.category)) return null;
  return maskDeep(
    removeUndefined({
      type: breadcrumb.type,
      category: breadcrumb.category,
      level: breadcrumb.level,
      timestamp: breadcrumb.timestamp,
    }),
  );
}

function scrubBreadcrumbs(breadcrumbs: Breadcrumb[]): Breadcrumb[] {
  return breadcrumbs.flatMap((breadcrumb) => scrubBreadcrumb(breadcrumb) ?? []);
}

/** ブラウザのセッション送信（ページを開くたびに送られる）を外す。エラーだけを送る方針のため。 */
export function withoutSessionIntegrations<T extends { name: string }>(integrations: T[]): T[] {
  return integrations.filter((integration) => integration.name !== BROWSER_SESSION_INTEGRATION);
}

/**
 * 許可リスト方式でイベントを組み立て直す。ここに書かれていないフィールド
 * （user, extra, request.data, cookies, headers, query_string, breadcrumb.data,
 * server_name, modules, fingerprint など）は送信されない。
 */
export function scrubEvent(event: ErrorEvent): ErrorEvent {
  const exceptionValues = event.exception?.values;
  const scrubbed = removeUndefined({
    event_id: event.event_id,
    timestamp: event.timestamp,
    platform: event.platform,
    level: event.level,
    type: event.type,
    release: event.release,
    dist: event.dist,
    environment: event.environment,
    sdk: event.sdk ? maskDeep(event.sdk) : undefined,
    transaction: maskOptional(event.transaction),
    message: maskOptional(event.message),
    logentry: event.logentry?.message
      ? { message: maskSensitiveText(event.logentry.message) }
      : undefined,
    exception: exceptionValues
      ? { values: exceptionValues.map(scrubException) }
      : undefined,
    tags: event.tags ? maskDeep(event.tags) : undefined,
    contexts: scrubContexts(event.contexts),
    request: scrubRequest(event.request),
    breadcrumbs: event.breadcrumbs ? scrubBreadcrumbs(event.breadcrumbs) : undefined,
    debug_meta: event.debug_meta,
  });
  return scrubbed as ErrorEvent;
}

export type SentryOptions = {
  dsn: string | undefined;
  enabled: boolean;
  environment: string;
  sendDefaultPii: false;
  tracePropagationTargets: string[];
  ignoreErrors: string[];
  beforeSend: (event: ErrorEvent) => ErrorEvent;
  beforeBreadcrumb: (breadcrumb: Breadcrumb) => Breadcrumb | null;
  integrations: typeof withoutSessionIntegrations;
};

export function createSentryOptions(
  dsn: string | undefined,
  environment: string,
): SentryOptions {
  return {
    dsn,
    enabled: Boolean(dsn),
    environment,
    sendDefaultPii: false,
    // tracesSampleRate は置かない（0 でも「計測あり」と扱われ、トレース用のコードが入るため）。
    tracePropagationTargets: [],
    ignoreErrors: IGNORED_ERRORS,
    beforeSend: scrubEvent,
    beforeBreadcrumb: scrubBreadcrumb,
    integrations: withoutSessionIntegrations,
  };
}

// process.env.NEXT_PUBLIC_* はドット記法で書かないと Next がビルド時に埋め込まない。
export const sentryOptions = createSentryOptions(
  process.env.NEXT_PUBLIC_SENTRY_DSN,
  process.env.NEXT_PUBLIC_VERCEL_ENV ?? "development",
);
