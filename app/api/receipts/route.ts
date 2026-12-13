/**
 * 領収書・根拠書類の閲覧ルート。
 *
 * GET /api/receipts?path=<object path>
 *   - 未ログイン: 401 (署名 URL は発行しない)
 *   - パス不正: 400 / ファイルなし: 404 / 発行失敗: 502
 *   - 成功: 短命の署名付き URL へ 302 リダイレクト
 *
 * `/api` は proxy.ts の公開パスなので、ここで必ず認証を確認する。
 * 発行前に、呼び出し元の RLS で読める論理削除されていない参照行を
 * can_read_receipt RPC で確認する。保存先の Storage 権限だけでは認可しない。
 */

import { NextResponse, type NextRequest } from "next/server";
import { resolveAuthContext } from "@/lib/auth/context";
import { createReceiptSignedUrl } from "@/lib/receipt-signing";
import {
  RECEIPT_VIEW_PATH_PARAM,
  isSafeReceiptObjectPath,
  toReceiptObjectPath,
} from "@/lib/receipt-url";
import { reportError } from "@/lib/report-error";

const NO_STORE_HEADERS = {
  "Cache-Control": "private, no-store",
  "Referrer-Policy": "no-referrer",
} as const;

function errorResponse(message: string, status: number): NextResponse {
  return new NextResponse(message, {
    status,
    headers: {
      ...NO_STORE_HEADERS,
      "Content-Type": "text/plain; charset=utf-8",
    },
  });
}

export async function GET(request: NextRequest): Promise<NextResponse> {
  const authResult = await resolveAuthContext();
  if (!authResult.ok) {
    return errorResponse("認証が必要です", 401);
  }

  const input = request.nextUrl.searchParams.get(RECEIPT_VIEW_PATH_PARAM);
  const path = toReceiptObjectPath(input, process.env.NEXT_PUBLIC_SUPABASE_URL);
  if (!path || !isSafeReceiptObjectPath(path)) {
    return errorResponse("ファイルの指定が不正です", 400);
  }

  let origin: string;
  try {
    if (!process.env.NEXT_PUBLIC_SUPABASE_URL) throw new Error("missing origin");
    origin = new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin;
  } catch {
    return errorResponse("ファイルを開けませんでした", 502);
  }

  const { data: allowed, error: lookupError } = await authResult.context.supabase.rpc(
    "can_read_receipt",
    { p_path: path, p_supabase_origin: origin },
  );
  if (lookupError) {
    reportError(new Error("Authorization lookup failed"), "GET /api/receipts");
    return errorResponse("ファイルを開けませんでした", 502);
  }
  if (!allowed) {
    return errorResponse("ファイルが見つかりません", 404);
  }

  const result = await createReceiptSignedUrl(path);
  if (!result.ok) {
    if (result.reason === "invalid_path") {
      return errorResponse("ファイルの指定が不正です", 400);
    }
    if (result.reason === "not_found") {
      return errorResponse("ファイルが見つかりません", 404);
    }
    return errorResponse("ファイルを開けませんでした", 502);
  }

  return NextResponse.redirect(result.signedUrl, {
    status: 302,
    headers: NO_STORE_HEADERS,
  });
}
