"""Standalone sandbox entry: bounded PDF pages to PNG, without Pillow or active content."""
import base64
import json
import math
import struct
import sys
import zlib
from pathlib import Path

import pypdfium2 as pdfium


def png_chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)


def render(data, pages=None):
    document = pdfium.PdfDocument(data)
    try:
        count = len(document)
        selected = pages or list(range(1, count + 1))
        if not selected or len(selected) > 20 or len(set(selected)) != len(selected):
            raise ValueError("select_at_most_20_unique_pages")
        if any(not isinstance(page, int) or not 1 <= page <= count for page in selected):
            raise ValueError("page_out_of_range")
        output, total = [], 0
        for number in selected:
            page = document[number - 1]
            try:
                width, height = page.get_size()
                if any(not math.isfinite(n) or n <= 0 or n * 1.5 > 4096 for n in (width, height)):
                    raise ValueError("render_dimension_limit")
                bitmap = page.render(scale=1.5, force_bitmap_format=pdfium.raw.FPDFBitmap_BGR,
                                     rev_byteorder=True, draw_annots=False, limit_image_cache=True)
                try:
                    raw = bytes(bitmap.buffer)
                    scanlines = b"".join(b"\0" + raw[y * bitmap.stride:y * bitmap.stride + bitmap.width * 3]
                                         for y in range(bitmap.height))
                    png = (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", struct.pack(">IIBBBBB", bitmap.width, bitmap.height, 8, 2, 0, 0, 0))
                           + png_chunk(b"IDAT", zlib.compress(scanlines)) + png_chunk(b"IEND", b""))
                    total += len(png)
                    if total > 16 * 1024**2:
                        raise ValueError("render_output_limit")
                    output.append({"page": number, "width": bitmap.width, "height": bitmap.height,
                                   "png_base64": base64.b64encode(png).decode("ascii")})
                finally:
                    bitmap.close()
            finally:
                page.close()
        return {"status": "succeeded", "spans": [], "pages": output, "page_count": count,
                "renderer_version": "pdfium-5.15.2"}
    finally:
        document.close()


if __name__ == "__main__":
    try:
        path, selected = sys.argv[1:]
        if Path(path).stat().st_size > 50 * 1024**2:
            raise ValueError("render_input_limit")
        result = render(Path(path).read_bytes(), json.loads(selected))
    except Exception as exc:
        result = {"status": "failed", "spans": [], "error": type(exc).__name__ + ":" + str(exc)[:120]}
    print(json.dumps(result))
