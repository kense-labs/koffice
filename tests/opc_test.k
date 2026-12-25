import std;
import archive.zip;
import koffice_opc;

fn test_opc_roundtrip_blank_docx_xlsx_pptx() {
    var docx_bytes: u8[>..] = [];
    assert(markup::create_blank_docx(docx_bytes, "Hello KOffice"));
    var docx = opc::Book { .. };
    assert(opc::open(docx_bytes, docx));
    assert(opc::detect_kind(docx) == opc::KIND_WORD);
    assert(find(opc::read(docx, "word/document.xml"), "Hello KOffice") > 0);

    var xlsx_bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(xlsx_bytes));
    var xlsx = opc::Book { .. };
    assert(opc::open(xlsx_bytes, xlsx));
    assert(opc::detect_kind(xlsx) == opc::KIND_SPREADSHEET);
    assert(find(opc::read(xlsx, "xl/workbook.xml"), "Sheet1") > 0);

    var pptx_bytes: u8[>..] = [];
    assert(markup::create_blank_pptx(pptx_bytes));
    var pptx = opc::Book { .. };
    assert(opc::open(pptx_bytes, pptx));
    assert(opc::detect_kind(pptx) == opc::KIND_PRESENTATION);
    assert(find(opc::read(pptx, "ppt/presentation.xml"), "sldIdLst") > 0);
}

fn test_opc_rejects_xxe_and_corrupt_archives() {
    var bad = opc::Book { .. };
    assert(!opc::open("not a zip archive", bad));

    // Craft a ZIP containing <!DOCTYPE in word/document.xml — must be rejected
    var pack = zip::Writer { .. };
    let xxe = "<?xml version=\"1.0\"?><!DOCTYPE foo [<!ENTITY xxe SYSTEM \"file:///etc/passwd\">]><w:document/>";
    assert(opc::add(pack, "word/document.xml", xxe));
    var raw: u8[>..] = [];
    assert(opc::finalize(pack, "word/document.xml", opc::override("word/document.xml", "wordprocessingml.document.main"), raw));
    var opened = opc::Book { .. };
    assert(!opc::open(raw, opened));
}
