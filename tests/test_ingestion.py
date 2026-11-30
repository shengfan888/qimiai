import io
import zipfile

import pytest
from fde.ingestion.parser import ParseLimit, parse_bytes
from fde.ingestion.sandbox import run_parser
from pypdf import PdfWriter


def package(parts):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w", zipfile.ZIP_DEFLATED) as archive:
        for path, value in parts.items():
            archive.writestr(path, value)
    return stream.getvalue()


def test_text_line_positions_and_bounded_output():
    parsed = parse_bytes("第一行\r\n\n目标证据".encode(), ".txt")
    assert parsed["spans"][1] == {"text": "目标证据", "location": {
        "kind": "text", "line": 3, "character_start": 6, "character_end": 10}}
    with pytest.raises(ParseLimit):
        parse_bytes(b"abcd", ".txt", max_chars=3)


def test_docx_paragraph_and_merged_cell_locations():
    data = package({"word/document.xml": '''<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
      <w:p><w:r><w:t>intro</w:t></w:r></w:p><w:tbl><w:tr>
      <w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr><w:p><w:r><w:t>merged</w:t></w:r></w:p></w:tc>
      <w:tc><w:p><w:r><w:t>target</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>'''})
    parsed = parse_bytes(data, ".docx")
    target = parsed["spans"][-1]
    assert target["text"] == "target"
    assert target["location"] == {"kind": "table_cell", "part": "word/document.xml",
                                   "paragraph": 3, "table": 1, "row": 1, "column": 3, "column_span": 1}


def test_xlsx_uses_actual_sheet_and_cell_not_dense_grid():
    data = package({
        "xl/workbook.xml": '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="收入" r:id="r1"/></sheets></workbook>',
        "xl/_rels/workbook.xml.rels": '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="r1" Target="worksheets/sheet5.xml"/></Relationships>',
        "xl/worksheets/sheet5.xml": '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="8"><c r="D8" t="inlineStr"><is><t>真实单元格</t></is></c><c r="F8"><f>1+2</f><v>3</v></c></row></sheetData></worksheet>',
    })
    spans = parse_bytes(data, ".xlsx")["spans"]
    assert spans[0]["location"]["sheet"] == "收入"
    assert spans[0]["location"]["cell"] == "D8"
    assert spans[1]["location"]["cached_formula_result"] is True
    assert spans[1]["text"] == "3"


def test_pptx_follows_relationship_slide_order():
    data = package({
        "ppt/presentation.xml": '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><p:sldIdLst><p:sldId r:id="r9"/></p:sldIdLst></p:presentation>',
        "ppt/_rels/presentation.xml.rels": '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="r9" Target="slides/slide9.xml"/></Relationships>',
        "ppt/slides/slide9.xml": '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:cSld><p:spTree><p:sp><p:nvSpPr><p:cNvPr id="42"/></p:nvSpPr><p:txBody><a:p><a:r><a:t>第一个可见页</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>',
    })
    location = parse_bytes(data, ".pptx")["spans"][0]["location"]
    assert location["slide"] == 1
    assert location["part"] == "ppt/slides/slide9.xml"
    assert location["shape_id"] == "42"


def test_pdf_blank_pages_require_ocr_without_fake_text():
    writer = PdfWriter()
    writer.add_blank_page(width=100, height=100)
    output = io.BytesIO()
    writer.write(output)
    parsed = parse_bytes(output.getvalue(), ".pdf")
    assert parsed["spans"] == []
    assert parsed["warnings"] == [{"code": "ocr_required", "page": 1}]


def test_corrupt_original_is_preserved_and_dev_isolation_is_explicit(monkeypatch):
    from fde.core.config import settings
    monkeypatch.setattr(settings, "parser_mode", "subprocess")
    original = b"this is not a ZIP document"
    parsed = run_parser(original, "broken.docx")
    assert parsed["status"] == "failed"
    assert parsed["spans"] == []
    assert parsed["warnings"] == [{"code": "original_retained"}]
    assert parsed["isolation"] == "development_subprocess_not_network_isolated"
    assert original == b"this is not a ZIP document"


def test_external_entities_and_archive_traversal_are_rejected():
    malicious = package({"word/document.xml": '<!DOCTYPE x [<!ENTITY entity SYSTEM "file:///etc/passwd">]><x>&entity;</x>'})
    with pytest.raises(Exception, match="EntitiesForbidden"):
        parse_bytes(malicious, ".docx")
    traversal = package({"../escape": "ignored"})
    with pytest.raises(ValueError, match="unsafe_archive_entry"):
        parse_bytes(traversal, ".docx")
