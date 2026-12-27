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

fn test_repeated_mutations_reclaim_only_superseded_bytes() {
    var book = opc::Book { .. };
    var payload: u8[>..] = [];
    payload.resize(65536,67);
    assert(opc::set_part(book,"first.bin","original"));
    assert(opc::set_part(book,"gone.bin","retired"));
    assert(opc::set_part(book,"keep.bin","unchanged"));
    assert(opc::delete_part(book,"gone.bin"));
    let keep = opc::index(book,"keep.bin");
    for i in 520 {
        payload[0] = (i%128) as u8;
        assert(opc::set_part(book,"first.bin",payload[..]));
        assert(opc::set_part(book,"second.bin",payload[..]));
        opc::compact(book);
    }
    assert(opc::index(book,"keep.bin") == keep);
    assert(opc::read(book,"keep.bin") == "unchanged" && opc::index(book,"gone.bin") < 0);
    assert(opc::read(book,"first.bin") == payload[..] && opc::read(book,"second.bin") == payload[..]);
    assert(opc::live_bytes(book) == 2*payload.len+9 && book.buffer.len <= opc::MAX_INFLATED);
    assert(opc::set_part(book,"second.bin","short"));
    opc::compact(book);
    assert(opc::read(book,"second.bin") == "short");
    assert(opc::read(book,"first.bin") == payload[..]);
}
