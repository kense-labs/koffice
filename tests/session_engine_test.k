import std;
import json;
import koffice_opc;
import koffice_docx;
import koffice_pptx;
import koffice_pdf;
import koffice_session;

fn session_stat(kind: const u8[:], src: const u8[:], key: const u8[:], expected: i64, query: const u8[:] = "") {
    let report = if query.len > 0 { session_engine::query_json(kind, src, query) }
        else { session_engine::inspect_json(kind, src) };
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, err = json::parse(report[..], nodes, decoded);
    assert(err.len == 0);
    let name, typed = json::as_string(json::member(root, "kind"));
    let count, present = json::as_i64(json::member(root, key));
    let size, known = json::as_i64(json::member(root, "bytes"));
    assert(typed && name == kind && present && count == expected && known && size == src.len);
}

fn test_session_engine_in_memory_word_and_markdown() {
    var original: u8[>..] = [];
    assert(markup::create_blank_docx(original, "合同"));
    var book = opc::Book { .. };
    assert(opc::open(original[..], book));
    assert(opc::set_part(book, "custom/preserved.bin", "opaque"));
    var input: u8[>..] = [];
    assert(opc::save_book(book, input));
    let unchanged = str(input[..]);
    let append = """{"action":"type_text","text":"新增 <&> 合同"}""";
    let changed = session_engine::edit("docx", input[..], append);
    assert(session_engine::validate("docx", changed[..]) && unchanged[..] == input[..]);
    session_stat("docx", changed[..], "paragraphs", 2);
    session_stat("docx", changed[..], "matches", 2, "合同");
    session_stat("docx", input[..], "matches", 0, "新增");
    var reopened = opc::Book { .. };
    assert(opc::open(changed[..], reopened));
    assert(opc::read(reopened, "custom/preserved.bin") == "opaque");
    assert(find(opc::read(reopened, "word/document.xml"), "新增 &lt;&amp;&gt; 合同") >= 0);
    assert(!session_engine::validate("pptx", changed[..]));
    assert(session_engine::inspect_json("xlsx", changed[..]).len == 0);

    let md = session_engine::edit("md", "# 说明", append);
    assert(md[..] == "# 说明\n新增 <&> 合同\n");
    session_stat("md", md[..], "headings", 1);
    session_stat("md", md[..], "matches", 1, "新增 <&>");
    var many: u8[>..] = [];
    for _ in 90 { many.push('x'); }
    session_stat("md", many[..], "matches", 90, "x");
    assert(find(session_engine::query_json("md", many[..], "x")[..], "\"truncated\":true") >= 0);
}

fn test_session_engine_xlsx_cache_reopen_and_noops() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    var book = opc::Book { .. };
    assert(opc::open(blank[..], book));
    let sheet = str("<worksheet xmlns=\"", markup::XL_NS, "\"><sheetData><row r=\"1\">",
        "<c r=\"A1\" s=\"0\" t=\"n\"><v>1</v></c><c r=\"B1\"><f>LEN(A1)</f><v>1</v></c>",
        "</row></sheetData></worksheet>");
    assert(opc::set_part(book, "xl/worksheets/sheet1.xml", sheet[..]));
    var original: u8[>..] = [];
    assert(opc::save_book(book, original));
    let put = """{"action":"set_cell","sheet":0,"row":0,"col":0,"text":"Budget"}""";
    let changed = session_engine::edit("xlsx", original[..], put);
    assert(session_engine::validate("xlsx", changed[..]));
    session_stat("xlsx", changed[..], "cells", 2);
    session_stat("xlsx", changed[..], "matches", 1, "Budget");
    session_stat("xlsx", original[..], "matches", 0, "Budget");
    var result = opc::Book { .. };
    assert(opc::open(changed[..], result));
    let src = opc::read(result, "xl/worksheets/sheet1.xml");
    assert(find(src, "r=\"A1\" s=\"0\" t=\"inlineStr\"") >= 0 && find(src, "<f>LEN(A1)</f><v>6</v>") >= 0);
    assert(opc::read(result, "xl/styles.xml") == opc::read(book, "xl/styles.xml"));
    assert(session_engine::edit("xlsx", changed[..], put).len == 0);
    let invalid = """{"action":"set_cell","sheet":1,"row":0,"col":0,"text":"X"}""";
    assert(session_engine::edit("xlsx", changed[..], invalid).len == 0);
    let next = session_engine::edit("xlsx", changed[..], """{"action":"set_cell","row":3,"col":1,"text":"=literal"}""");
    session_stat("xlsx", next[..], "cells", 3);
    session_stat("xlsx", next[..], "matches", 1, "=literal");
}

fn test_session_engine_pptx_and_pdf_reopen() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_pptx(blank));
    let add = """{"action":"add_slide","text":"计划 <&>"}""";
    let first = session_engine::edit("pptx", blank[..], add);
    let second = session_engine::edit("pptx", first[..], add);
    session_stat("pptx", blank[..], "slides", 0);
    session_stat("pptx", first[..], "slides", 1);
    session_stat("pptx", second[..], "slides", 2);
    session_stat("pptx", second[..], "matches", 2, "计划 <&>");
    var book = opc::Book { .. };
    var deck = pptx::PresentationDeck { .. };
    assert(opc::open(second[..], book) && slide_import::load(book, deck));
    assert(deck.elements.len == 2 && deck.elements[1].slide_index == 1 && deck.elements[1].text[..] == "计划 <&>");

    var source = writer::WriterDocument { .. };
    writer::doc_init(source, "", "");
    writer::add_paragraph(source, "KOffice report", 24);
    writer::add_page_break(source);
    writer::add_paragraph(source, "Final report", 24);
    var pdf_bytes: u8[>..] = [];
    assert(writer::export_searchable_pdf(source, pdf_bytes));
    let rotate = """{"action":"rotate_pdf","delta":-90,"page":1}""";
    let turned = session_engine::edit("pdf", pdf_bytes[..], rotate);
    assert(starts_with(turned[..], pdf_bytes[..]));
    session_stat("pdf", turned[..], "pages", 2);
    session_stat("pdf", turned[..], "matches", 2, "report");
    var reopened = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(turned[..], reopened));
    assert(reopened.pages[0].rotation_deg == 0 && reopened.pages[1].rotation_deg == 270);
    assert(session_engine::edit("pdf", turned[..], """{"action":"rotate_pdf","delta":90,"page":2}""").len == 0);
}

fn test_session_engine_rejects_ambiguous_or_oversized_input() {
    let bad: const u8[:][8] = [
        """[{"action":"type_text","text":"x"}]""",
        """{"action":"type_text","action":"save","text":"x"}""",
        """{"action":"type_text","text":"x","te\u0078t":"y"}""",
        """{"action":"type_text","text":"x","output":"file"}""",
        """{"action":"type_text","text":false}""",
        """{"action":"type_text","text":"\u0000"}""",
        """{"action":"type_text","text":""}""",
        """{"action":"save","text":"x"}"""
    ];
    for raw in bad {
        assert(!session_engine::valid_command("md", raw));
        assert(session_engine::edit("md", "seed", raw).len == 0);
    }
    assert(!session_engine::valid_command("xlsx", """{"action":"set_cell","row":0,"col":-1,"text":"x"}"""));
    assert(!session_engine::valid_command("xlsx", """{"action":"set_cell","row":0,"col":1.0,"text":"x"}"""));
    assert(!session_engine::valid_command("xlsx", """{"action":"set_cell","row":1,"col":2,"text":"x","sheet":null}"""));
    assert(!session_engine::valid_command("pdf", """{"action":"rotate_pdf","delta":360}"""));
    assert(!session_engine::valid_command("pdf", """{"action":"rotate_pdf","delta":90,"page":0,"page":1}"""));
    assert(!session_engine::valid_command("pptx", """{"action":"add_slide","text":"x","path":"/"}"""));
    var long: u8[>..] = [];
    long.resize(257, 'a');
    let large = str("{\"action\":\"add_slide\",\"text\":\"", long[..], "\"}");
    assert(!session_engine::valid_command("pptx", large[..]));
    long.resize(session_engine::MAX_INPUT + 1, 'x');
    assert(!session_engine::validate("md", long[..]) && !session_engine::validate("unknown", "test"));
    assert(session_engine::query_json("md", "valid", "").len == 0);
    assert(!session_engine::validate("pdf", "invalid") && !session_engine::validate("docx", "invalid"));
    let broken: u8[3] = [97, 0, 98];
    assert(!session_engine::validate("md", broken[..]));
}

fn test_session_engine_binding_and_full_sheet_values() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw, "Original"));
    var package = opc::Book { .. };
    assert(opc::open(raw[..], package));
    let main = str(opc::read(package, "word/document.xml"));
    let rel = opc::relation(1, "officeDocument", "/word/document.xml");
    let append = """{"action":"type_text","text":"new"}""";
    var bytes: u8[>..] = [];
    assert(opc::set_part(package, "_rels/.rels", opc::relations(rel[..])[..]));
    assert(opc::save_book(package, bytes) && session_engine::validate("docx", bytes[..]));
    assert(opc::set_part(package, "word/current.xml", main[..]));
    let other = opc::relation(2, "officeDocument", "word/current.xml");
    for i in 2 {
        let links = if i == 0 { str(other[..]) } else { str(rel[..], other[..]) };
        assert(opc::set_part(package, "_rels/.rels", opc::relations(links[..])[..]));
        bytes.clear();
        assert(opc::save_book(package, bytes));
        assert(!session_engine::validate("docx", bytes[..]));
        assert(session_engine::edit("docx", bytes[..], append).len == 0);
    }
    assert(opc::set_part(package, "_rels/.rels", opc::relations(rel[..])[..]));
    let bad = str("<Types xmlns=\"", opc::SCHEMA, "package/2006/content-types\">",
                  opc::override("word/document.xml", "spreadsheetml.sheet.main")[..], "</Types>");
    assert(opc::set_part(package, "[Content_Types].xml", bad[..]));
    bytes.clear();
    assert(opc::save_book(package, bytes) && !session_engine::validate("docx", bytes[..]));

    var blank: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(blank) && opc::open(blank[..], book));
    let put = """{"action":"set_cell","row":0,"col":1,"text":"12"}""";
    var long: u8[>..] = [];
    long.resize(300, 'x');
    let shared = str("<sst xmlns=\"",markup::XL_NS,"\"><si><t>",long[..],"</t></si></sst>");
    assert(opc::set_part(book, "xl/sharedStrings.xml", shared[..]));
    for i in 4 {
        let input = if i == 0 { str("s\"><v>0</v>") } else if i == 1 { str("str\"><v>",long[..],"</v>") }
            else { str("inlineStr\"><is><t>",long[..if i == 2 { 300 } else { 256 }],"</t></is>") };
        let src = str("<worksheet xmlns=\"", markup::XL_NS, "\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"",input[..],
            "</c><c r=\"B1\" t=\"str\"><v>1</v></c><c r=\"C1\"><f>LEN(A1)+LEN(B1)</f><v>301</v></c></row></sheetData></worksheet>");
        assert(opc::set_part(book, "xl/worksheets/sheet1.xml", src[..]));
        bytes.clear();
        assert(opc::save_book(book, bytes));
        assert(session_engine::validate("xlsx", bytes[..]) == (i == 3));
        assert((session_engine::edit("xlsx", bytes[..], put).len > 0) == (i == 3));
    }
}
