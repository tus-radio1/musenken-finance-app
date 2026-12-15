/**
 * Leading-byte signature check for receipt uploads (Issue #183).
 *
 * Storage records the Content-Type the client declared, so the declared MIME
 * type alone proves nothing about the stored bytes. Completion reads the first
 * RECEIPT_SIGNATURE_HEAD_BYTES of the object and compares them with the
 * well-known signature of the declared type. This is not content scanning: it
 * only rejects files whose first bytes cannot belong to the declared format.
 *
 * Pure and dependency-free so both the server action and tests can use it.
 */
import type { ReceiptMimeType } from "@/lib/receipt-upload";

/** How many leading bytes completion reads. PDF viewers accept the header anywhere in this window. */
export const RECEIPT_SIGNATURE_HEAD_BYTES = 1024;

const JPEG_MAGIC = [0xff, 0xd8, 0xff];
const PNG_MAGIC = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const GIF87A_MAGIC = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61];
const GIF89A_MAGIC = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61];
const RIFF_MAGIC = [0x52, 0x49, 0x46, 0x46];
const WEBP_MAGIC = [0x57, 0x45, 0x42, 0x50];
const TIFF_LE_MAGIC = [0x49, 0x49, 0x2a, 0x00];
const TIFF_BE_MAGIC = [0x4d, 0x4d, 0x00, 0x2a];
const BMP_MAGIC = [0x42, 0x4d];
const PDF_MAGIC = [0x25, 0x50, 0x44, 0x46, 0x2d];
const FTYP_MAGIC = [0x66, 0x74, 0x79, 0x70];

/** Brands that identify a HEIF-family still image. HEIC and HEIF files are labelled inconsistently, so both MIME types accept the same set. */
const HEIF_BRANDS = new Set([
  "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1", "mif2",
]);

const FTYP_BOX_HEADER_BYTES = 12;
const FTYP_FIRST_COMPATIBLE_BRAND_OFFSET = 16;
const BRAND_BYTES = 4;

function startsWithAt(head: Uint8Array, magic: readonly number[], offset = 0): boolean {
  if (head.length < offset + magic.length) return false;
  return magic.every((byte, index) => head[offset + index] === byte);
}

function readBrand(head: Uint8Array, offset: number): string {
  return String.fromCharCode(...head.subarray(offset, offset + BRAND_BYTES));
}

function matchesHeif(head: Uint8Array): boolean {
  if (head.length < FTYP_BOX_HEADER_BYTES || !startsWithAt(head, FTYP_MAGIC, 4)) return false;
  if (HEIF_BRANDS.has(readBrand(head, 8))) return true;

  // The ftyp box size is big-endian. A size below 16 (including 0 and 1, the
  // "to end of file" and "64-bit size" forms) has no readable brand list here.
  const boxSize = new DataView(head.buffer, head.byteOffset, head.byteLength).getUint32(0);
  if (boxSize < FTYP_FIRST_COMPATIBLE_BRAND_OFFSET) return false;
  const end = Math.min(boxSize, head.length);
  for (let offset = FTYP_FIRST_COMPATIBLE_BRAND_OFFSET; offset + BRAND_BYTES <= end; offset += BRAND_BYTES) {
    if (HEIF_BRANDS.has(readBrand(head, offset))) return true;
  }
  return false;
}

function matchesPdf(head: Uint8Array): boolean {
  const window = head.subarray(0, RECEIPT_SIGNATURE_HEAD_BYTES);
  for (let offset = 0; offset + PDF_MAGIC.length <= window.length; offset += 1) {
    if (startsWithAt(window, PDF_MAGIC, offset)) return true;
  }
  return false;
}

/** Whether the leading bytes are a plausible start for a file of the declared MIME type. */
export function matchesReceiptSignature(mimeType: ReceiptMimeType, head: Uint8Array): boolean {
  switch (mimeType) {
    case "image/jpeg":
      return startsWithAt(head, JPEG_MAGIC);
    case "image/png":
      return startsWithAt(head, PNG_MAGIC);
    case "image/gif":
      return startsWithAt(head, GIF87A_MAGIC) || startsWithAt(head, GIF89A_MAGIC);
    case "image/webp":
      return startsWithAt(head, RIFF_MAGIC) && startsWithAt(head, WEBP_MAGIC, 8);
    case "image/tiff":
      return startsWithAt(head, TIFF_LE_MAGIC) || startsWithAt(head, TIFF_BE_MAGIC);
    case "image/bmp":
      return startsWithAt(head, BMP_MAGIC);
    case "image/heic":
    case "image/heif":
      return matchesHeif(head);
    case "application/pdf":
      return matchesPdf(head);
    default:
      return false;
  }
}
