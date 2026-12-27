import std;
import os;
import koffice_docx;
import koffice_formula;
import koffice_layout;
import koffice_markdown;
import koffice_opc;
import koffice_pdf;
import koffice_pptx;
import koffice_raster;
import koffice_surface;
import koffice_ui;
import koffice_xlsx;

fn section_fixture(body: const u8[:]) -> u8[>..] {
    return str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",body,"</w:body></w:document>");
}

fn test_document_page_setup_defaults_and_valid_landscape() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"","");
    assert(doc.section.width_px == 794 && doc.section.height_px == 1123);
    assert(doc.section.margin_left == 96 && doc.section.margin_top == 96);
    let partial = section_fixture("""
        <w:sectPr><w:pgSz w:w="11906" w:h="16838"/>
        <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr>
    """);
    let standard = writer::imported_section(partial[..]);
    assert(standard.size_preset == writer::PAGE_A4 && standard.orientation == writer::ORIENT_PORTRAIT);
    assert(standard.margin_left == 87 && standard.margin_right == 87);
    assert(standard.margin_top == 94 && standard.margin_bottom == 94);
    let letter = section_fixture("""
        <w:sectPr><w:pgSz w:w="15840" w:h="12240" w:orient="landscape" w:code="1"/>
        <w:pgMar w:top="-720" w:bottom="360" w:left="1440" w:right="1080"
          w:header="300" w:footer="0" w:gutter="150"/><w:rtlGutter/>
        <w:sectPrChange><w:sectPr><w:pgSz w:w="2000" w:h="3000"/></w:sectPr></w:sectPrChange></w:sectPr>
    """);
    let spec = writer::imported_section(letter[..]);
    assert(spec.size_preset == writer::PAGE_LETTER && spec.orientation == writer::ORIENT_LANDSCAPE);
    assert(spec.width_px == 1056 && spec.height_px == 816);
    assert(spec.margin_left == 96 && spec.margin_right == 82 && spec.gutter == 10);
    assert(spec.margin_top == 48 && spec.margin_bottom == 24);
}

fn test_document_page_setup_namespaces_invalid_and_multiple_sections() {
    let alternate = """
        <document xmlns="http://purl.oclc.org/ooxml/wordprocessingml/main">
        <body xmlns:x="http://purl.oclc.org/ooxml/wordprocessingml/main">
        <sectPr><pgSz x:w="9000" x:h="3000"></pgSz>
        <pgSz xmlns="urn:extension" x:w="1" x:h="1"/>
        <pgMar x:left="300" x:right="450" x:top="600" x:bottom="750" x:gutter="60" x:header="1" x:footer="2"/>
        </sectPr></body></document>
    """;
    let native = writer::imported_section(alternate);
    assert(native.size_preset == writer::PAGE_CUSTOM && native.orientation == writer::ORIENT_LANDSCAPE);
    assert(native.width_px == 600 && native.height_px == 200 && native.margin_left == 24 && native.margin_right == 30);
    let invalid: const u8[:][8] = [
        """<w:sectPr><w:pgSz w:w="0" w:h="3000"/></w:sectPr>""",
        """<w:sectPr><w:pgSz w:w="4000" w:h="31681"/></w:sectPr>""",
        """<w:sectPr><w:pgSz w:w="4000" w:h="3000" w:orient="bad"/></w:sectPr>""",
        """<w:sectPr><w:pgSz xmlns:q="urn:foreign" q:w="4000" w:h="3000"/></w:sectPr>""",
        """<w:sectPr><w:pgSz w:w="4000" w:h="3000"><w:old/></w:pgSz></w:sectPr>""",
        """<w:sectPr><w:pgSz w:w="4000" w:h="3000"/><w:pgSz w:w="6000" w:h="9000"/></w:sectPr>""",
        """<w:sectPr/><w:sectPr><w:pgSz w:w="4000" w:h="3000"/></w:sectPr>""",
        """<w:p><w:pPr><w:sectPr/></w:pPr></w:p><w:sectPr><w:pgSz w:w="9000" w:h="3000"/></w:sectPr>"""
    ];
    for raw in invalid {
        let xml = section_fixture(raw);
        let page = writer::imported_section(xml[..]);
        assert(page.size_preset == writer::PAGE_A4 && page.width_px == 794 && page.height_px == 1123);
    }
    let tiny = section_fixture("""
        <w:sectPr><w:pgSz w:w="1" w:h="1"/>
        <w:pgMar w:top="2147483647" w:bottom="-2147483648" w:left="30000" w:right="30000"
          w:header="0" w:footer="0" w:gutter="0"/></w:sectPr>
    """);
    let bounded = writer::imported_section(tiny[..]);
    assert(bounded.width_px == 96 && bounded.height_px == 96);
    assert(bounded.margin_left == 46 && bounded.margin_top == 46);
}

fn test_document_page_setup_wrap_hit_edit_save_and_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-page-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/页面 layout.docx");
    let setup = """
        <w:sectPr><w:pgSz w:w="3600" w:h="3600"/>
        <w:pgMar w:top="1440" w:bottom="1440" w:left="1440" w:right="1440"
          w:header="120" w:footer="0" w:gutter="0"/><v:opaque xmlns:v="urn:vendor"/></w:sectPr>
    """;
    let xml = section_fixture(str("<w:p><w:r><w:t>ABCDEFGHIJKLMN</w:t></w:r></w:p><w:p><w:r><w:t>Next</w:t></w:r></w:p>",setup));
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"word/document.xml",xml[..]));
    bytes.clear();
    assert(opc::save_book(book,bytes) && write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    assert(doc.section.width_px == 240 && doc.section.height_px == 240);
    var spec = koffice_surface::DocumentSurfaceSpec { zoom_pct: 100, .. };
    var lines: koffice_surface::DocumentLine[>..] = [];
    var result = layout::LayoutResult { .. };
    var c = raster::Canvas { .. };
    assert(koffice_surface::document_text_layout(c,spec,doc,lines,result));
    assert(lines.len == 4 && lines[2].first == 12 && result.pages.len == 2);
    let p,b = koffice_surface::document_hit(spec,doc,624,504);
    assert(p == 1 && b == 13);
    spec.zoom_pct = 150;
    let paragraph,offset = koffice_surface::document_hit(spec,doc,604,285);
    assert(paragraph == 1 && offset == 0);
    let edit = """[{"action":"select_text","paragraph":2,"start":0,"end":4},{"action":"type_text","text":"保存"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws,edit,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 1);
    assert(doc.section.width_px == 240 && doc.section.height_px == 240 && doc.text_pool[..] == "ABCDEFGHIJKLMN保存");
    var saved: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(read_file(path[..],saved) && opc::open(saved[..],reopened));
    assert(find(opc::read(reopened,"word/document.xml"),setup) >= 0);
}
