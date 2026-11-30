"""Deterministic document parser; run only through sandbox.py in the application.

No Office automation, macros, URL resolution, embedded-object execution or model calls.
Locations refer to the source structure, never fabricated visual page numbers.
"""

import io
import json
import posixpath
import re
import sys
import zipfile
from pathlib import Path, PurePosixPath

from defusedxml import ElementTree
from pypdf import PdfReader

PARSER_VERSION = "native-v1"
W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
S = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
P = "{http://schemas.openxmlformats.org/presentationml/2006/main}"
A = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
PKG_R = "{http://schemas.openxmlformats.org/package/2006/relationships}"


class ParseLimit(ValueError):
    pass


class Collector:
    def __init__(self, maximum):
        self.maximum = maximum
        self.characters = 0
        self.spans = []

    def add(self, text, location):
        if not text or not text.strip():
            return
        self.characters += len(text)
        if self.characters > self.maximum or len(self.spans) >= 10000:
            raise ParseLimit("extracted_output_limit")
        self.spans.append({"text": text, "location": location})


def safe_zip(data):
    archive = zipfile.ZipFile(io.BytesIO(data))
    infos = archive.infolist()
    if len(infos) > 10000 or sum(info.file_size for info in infos) > 200 * 1024**2:
        raise ParseLimit("archive_expansion_limit")
    names = set()
    for info in infos:
        if (info.filename in names or info.filename.startswith("/") or "\\" in info.filename
                or ".." in PurePosixPath(info.filename).parts or info.flag_bits & 1):
            raise ValueError("unsafe_archive_entry")
        names.add(info.filename)
        if info.file_size > 50 * 1024**2 or (info.file_size > 1024**2 and info.file_size > max(info.compress_size, 1) * 200):
            raise ParseLimit("archive_entry_limit")
    return archive


def xml(archive, name):
    return ElementTree.fromstring(archive.read(name))


def relationships(archive, part):
    directory, filename = posixpath.split(part)
    relfile = posixpath.join(directory, "_rels", filename + ".rels")
    root = xml(archive, relfile)
    output = {}
    for relation in root.findall(PKG_R + "Relationship"):
        if relation.get("TargetMode") == "External":
            continue
        target = relation.get("Target", "")
        target = target.lstrip("/") if target.startswith("/") else posixpath.normpath(posixpath.join(directory, target))
        if target.startswith("../") or ":" in target or "\\" in target:
            raise ValueError("unsafe_package_relationship")
        output[relation.get("Id")] = target
    return output


def word_text(paragraph):
    fragments = []
    for node in paragraph.iter():
        if node.tag == W + "t":
            fragments.append(node.text or "")
        elif node.tag == W + "tab":
            fragments.append("\t")
        elif node.tag in {W + "br", W + "cr"}:
            fragments.append("\n")
    return "".join(fragments)


def parse_docx(data, output):
    with safe_zip(data) as archive:
        body = xml(archive, "word/document.xml").find(W + "body")
        if body is None:
            raise ValueError("missing_document_body")
        parents = {child: parent for parent in body.iter() for child in parent}
        tables = {table: number for number, table in enumerate(body.iter(W + "tbl"), 1)}
        for number, paragraph in enumerate(body.iter(W + "p"), 1):
            location = {"kind": "paragraph", "part": "word/document.xml", "paragraph": number}
            ancestor, cell, row, table = paragraph, None, None, None
            while ancestor in parents:
                ancestor = parents[ancestor]
                if cell is None and ancestor.tag == W + "tc":
                    cell = ancestor
                if row is None and ancestor.tag == W + "tr":
                    row = ancestor
                if ancestor.tag == W + "tbl":
                    table = ancestor
                    break
            if cell is not None and row is not None and table is not None:
                before = row.find(f"{W}trPr/{W}gridBefore")
                column = 1 + (int(before.get(W + "val", "0")) if before is not None else 0)
                span = 1
                for candidate in row.findall(W + "tc"):
                    span_node = candidate.find(f"{W}tcPr/{W}gridSpan")
                    span = int(span_node.get(W + "val", "1")) if span_node is not None else 1
                    if candidate is cell:
                        break
                    column += span
                location.update(kind="table_cell", table=tables[table], row=table.findall(W + "tr").index(row) + 1,
                                column=column, column_span=span)
            output.add(word_text(paragraph), location)


def parse_xlsx(data, output):
    with safe_zip(data) as archive:
        shared = []
        if "xl/sharedStrings.xml" in archive.namelist():
            shared = ["".join(node.text or "" for node in item.iter(S + "t")) for item in xml(archive, "xl/sharedStrings.xml").findall(S + "si")]
        workbook = xml(archive, "xl/workbook.xml")
        rels = relationships(archive, "xl/workbook.xml")
        sheets = workbook.find(S + "sheets")
        if sheets is None:
            raise ValueError("missing_workbook_sheets")
        for sheet in sheets:
            part = rels.get(sheet.get(R + "id"))
            if not part:
                continue
            root = xml(archive, part)
            for cell in root.findall(f"{S}sheetData/{S}row/{S}c"):
                address = cell.get("r", "")
                if not re.fullmatch(r"[A-Z]+[1-9][0-9]*", address):
                    raise ValueError("invalid_cell_address")
                value = cell.find(S + "v")
                kind = cell.get("t", "n")
                content = value.text or "" if value is not None else ""
                if kind == "s":
                    content = shared[int(content)]
                elif kind == "inlineStr":
                    inline = cell.find(S + "is")
                    content = "".join(inline.itertext()) if inline is not None else ""
                formula = cell.find(S + "f")
                output.add(content, {"kind": "cell", "part": part, "sheet": sheet.get("name"),
                           "cell": address, "value_type": kind, "cached_formula_result": formula is not None})


def parse_pptx(data, output):
    with safe_zip(data) as archive:
        presentation = xml(archive, "ppt/presentation.xml")
        rels = relationships(archive, "ppt/presentation.xml")
        slides = presentation.find(P + "sldIdLst")
        if slides is None:
            raise ValueError("missing_presentation_slides")
        for slide_number, slide in enumerate(slides, 1):
            part = rels.get(slide.get(R + "id"))
            if not part:
                continue
            root = xml(archive, part)
            for shape in root.iter(P + "sp"):
                prop = shape.find(f"{P}nvSpPr/{P}cNvPr")
                shape_id = prop.get("id") if prop is not None else None
                for number, paragraph in enumerate(shape.findall(f"{P}txBody/{A}p"), 1):
                    content = "".join(node.text or "" for node in paragraph.iter(A + "t"))
                    output.add(content, {"kind": "slide_text", "part": part, "slide": slide_number,
                                         "shape_id": shape_id, "paragraph": number})
            for table_number, table in enumerate(root.iter(A + "tbl"), 1):
                for row_number, row in enumerate(table.findall(A + "tr"), 1):
                    for column, cell in enumerate(row.findall(A + "tc"), 1):
                        for number, paragraph in enumerate(cell.findall(f"{A}txBody/{A}p"), 1):
                            output.add("".join(node.text or "" for node in paragraph.iter(A + "t")),
                                       {"kind": "slide_table_cell", "part": part, "slide": slide_number,
                                        "table": table_number, "row": row_number, "column": column, "paragraph": number})


def parse_bytes(data, suffix, *, max_chars=1000000):
    output = Collector(max_chars)
    suffix = suffix.lower()
    warnings = []
    if suffix == ".txt":
        encoding = "utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig"
        value = data.decode(encoding, errors="strict")
        offset = 0
        for number, line in enumerate(value.splitlines(keepends=True), 1):
            output.add(line.rstrip("\r\n"), {"kind": "text", "line": number, "character_start": offset,
                                             "character_end": offset + len(line.rstrip("\r\n"))})
            offset += len(line)
    elif suffix == ".pdf":
        reader = PdfReader(io.BytesIO(data), strict=True)
        if reader.is_encrypted:
            raise ValueError("encrypted_pdf")
        if len(reader.pages) > 1000:
            raise ParseLimit("pdf_page_limit")
        for number, page in enumerate(reader.pages, 1):
            value = page.extract_text() or ""
            output.add(value, {"kind": "page", "page": number})
            if not value.strip():
                warnings.append({"code": "ocr_required", "page": number})
    elif suffix == ".docx":
        parse_docx(data, output)
        warnings.append({"code": "body_only", "detail": "Headers, footers and embedded objects are not parsed."})
    elif suffix == ".xlsx":
        parse_xlsx(data, output)
        warnings.append({"code": "cached_values_only", "detail": "Formulas and external links are never evaluated."})
    elif suffix == ".pptx":
        parse_pptx(data, output)
        warnings.append({"code": "slide_text_only", "detail": "Images and speaker notes require separate processing."})
    else:
        return {"status": "unsupported", "parser_version": PARSER_VERSION, "spans": [],
                "warnings": [{"code": "original_retained", "detail": "No deterministic parser supports this format."}]}
    return {"status": "succeeded", "parser_version": PARSER_VERSION, "spans": output.spans, "warnings": warnings}


def main():
    try:
        path, suffix, max_bytes, max_chars = sys.argv[1:]
        if Path(path).stat().st_size > int(max_bytes):
            raise ParseLimit("input_size_limit")
        result = parse_bytes(Path(path).read_bytes(), suffix, max_chars=int(max_chars))
    except Exception as exc:
        result = {"status": "failed", "parser_version": PARSER_VERSION, "spans": [],
                  "warnings": [{"code": "original_retained"}],
                  "error": type(exc).__name__ + ":" + str(exc)[:160]}
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
