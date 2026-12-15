import { describe, expect, it } from "vitest";
import { ALLOWED_RECEIPT_MIME_TYPES, type ReceiptMimeType } from "@/lib/receipt-upload";
import { RECEIPT_SIGNATURE_HEAD_BYTES, matchesReceiptSignature } from "@/lib/receipt-signature";

const ascii = (text: string) => Array.from(text, (char) => char.charCodeAt(0));
const bytes = (...parts: Array<number[] | string>) =>
  Uint8Array.from(parts.flatMap((part) => (typeof part === "string" ? ascii(part) : part)));
const uint32 = (value: number) => [(value >>> 24) & 0xff, (value >>> 16) & 0xff, (value >>> 8) & 0xff, value & 0xff];
const padding = (length: number) => new Array<number>(length).fill(0);

/** An ftyp box: size, "ftyp", major brand, minor version, then compatible brands. */
function ftypBox(major: string, compatible: string[], declaredSize?: number) {
  const size = declaredSize ?? 16 + compatible.length * 4;
  return bytes(uint32(size), "ftyp", major, [0, 0, 0, 0], ...compatible);
}

const POSITIVE: Record<ReceiptMimeType, Uint8Array> = {
  "image/jpeg": bytes([0xff, 0xd8, 0xff, 0xe0], padding(8)),
  "image/png": bytes([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], padding(8)),
  "image/gif": bytes("GIF89a", padding(8)),
  "image/webp": bytes("RIFF", uint32(1234), "WEBPVP8 "),
  "image/tiff": bytes("II*", [0], padding(8)),
  "image/bmp": bytes("BM", padding(12)),
  "image/heic": ftypBox("heic", ["mif1"]),
  "image/heif": ftypBox("mif1", ["heic"]),
  "application/pdf": bytes("%PDF-1.4\n", padding(8)),
};

describe("matchesReceiptSignature", () => {
  it("covers every allowed receipt MIME type", () => {
    expect(Object.keys(POSITIVE).sort()).toEqual([...ALLOWED_RECEIPT_MIME_TYPES].sort());
  });

  it.each(Object.entries(POSITIVE))("accepts a %s header", (mimeType, head) => {
    expect(matchesReceiptSignature(mimeType as ReceiptMimeType, head)).toBe(true);
  });

  it("accepts the other GIF and TIFF variants", () => {
    expect(matchesReceiptSignature("image/gif", bytes("GIF87a", padding(4)))).toBe(true);
    expect(matchesReceiptSignature("image/tiff", bytes("MM", [0, 0x2a], padding(4)))).toBe(true);
  });

  it.each(Object.keys(POSITIVE) as ReceiptMimeType[])("rejects %s for empty, short and text input", (mimeType) => {
    expect(matchesReceiptSignature(mimeType, new Uint8Array())).toBe(false);
    expect(matchesReceiptSignature(mimeType, bytes("<html><body>not a receipt</body></html>"))).toBe(false);
    expect(matchesReceiptSignature(mimeType, bytes([0x00]))).toBe(false);
  });

  it("rejects a header that belongs to a different declared type", () => {
    expect(matchesReceiptSignature("image/png", POSITIVE["image/jpeg"])).toBe(false);
    expect(matchesReceiptSignature("application/pdf", POSITIVE["image/png"])).toBe(false);
    expect(matchesReceiptSignature("image/jpeg", POSITIVE["application/pdf"])).toBe(false);
    expect(matchesReceiptSignature("image/webp", bytes("RIFF", uint32(1), "WAVEfmt "))).toBe(false);
  });

  it("rejects truncated signatures", () => {
    expect(matchesReceiptSignature("image/jpeg", bytes([0xff, 0xd8]))).toBe(false);
    expect(matchesReceiptSignature("image/png", bytes([0x89, 0x50, 0x4e, 0x47]))).toBe(false);
    expect(matchesReceiptSignature("image/gif", bytes("GIF89"))).toBe(false);
    expect(matchesReceiptSignature("image/webp", bytes("RIFF", uint32(4), "WEB"))).toBe(false);
    expect(matchesReceiptSignature("image/tiff", bytes("II*"))).toBe(false);
    expect(matchesReceiptSignature("image/bmp", bytes("B"))).toBe(false);
    expect(matchesReceiptSignature("application/pdf", bytes("%PDF"))).toBe(false);
    expect(matchesReceiptSignature("image/heic", bytes(uint32(16), "ftyp", "hei"))).toBe(false);
  });

  describe("pdf", () => {
    it("accepts the header after a BOM and whitespace within the first 1024 bytes", () => {
      expect(matchesReceiptSignature("application/pdf", bytes([0xef, 0xbb, 0xbf], "\r\n  %PDF-1.7\n"))).toBe(true);
      expect(matchesReceiptSignature("application/pdf", bytes(padding(RECEIPT_SIGNATURE_HEAD_BYTES - 5), "%PDF-"))).toBe(true);
    });

    it("rejects a header that starts at or beyond byte 1024", () => {
      expect(matchesReceiptSignature("application/pdf", bytes(padding(RECEIPT_SIGNATURE_HEAD_BYTES - 4), "%PDF-"))).toBe(false);
      expect(matchesReceiptSignature("application/pdf", bytes(padding(RECEIPT_SIGNATURE_HEAD_BYTES), "%PDF-"))).toBe(false);
    });
  });

  describe("heic / heif", () => {
    it.each(["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1", "mif2"])(
      "accepts the %s major brand for both MIME types",
      (brand) => {
        const head = ftypBox(brand, []);
        expect(matchesReceiptSignature("image/heic", head)).toBe(true);
        expect(matchesReceiptSignature("image/heif", head)).toBe(true);
      },
    );

    it("accepts a compatible brand when the major brand is unknown", () => {
      const head = ftypBox("isom", ["iso2", "heic"]);
      expect(matchesReceiptSignature("image/heif", head)).toBe(true);
      expect(matchesReceiptSignature("image/heic", head)).toBe(true);
    });

    it("rejects an ftyp box of another family such as mp4 or avif without HEIF brands", () => {
      expect(matchesReceiptSignature("image/heic", ftypBox("isom", ["iso2", "mp41"]))).toBe(false);
      expect(matchesReceiptSignature("image/heif", ftypBox("avif", ["miaf"]))).toBe(false);
    });

    it("ignores compatible brands past the declared box size", () => {
      const head = Uint8Array.from([...ftypBox("isom", ["iso2"], 20), ...ascii("heic")]);
      expect(matchesReceiptSignature("image/heic", head)).toBe(false);
    });

    it("bounds the compatible brand scan by the head when the declared size is larger", () => {
      const head = ftypBox("isom", ["iso2", "heic"], 4096);
      expect(matchesReceiptSignature("image/heic", head)).toBe(true);
      expect(matchesReceiptSignature("image/heic", ftypBox("isom", ["iso2", "mp41"], 4096))).toBe(false);
    });

    it("rejects data whose ftyp marker is not at offset 4", () => {
      expect(matchesReceiptSignature("image/heic", bytes(uint32(16), "free", "heic", padding(4)))).toBe(false);
    });
  });
});
