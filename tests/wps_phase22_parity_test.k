import std;
import koffice_xlsx;
import koffice_docx;
import koffice_pptx;
import koffice_opc;

fn test_xlsx_indexed_color_palette_resolution() {
    var styles_out: xlsx::GridCellStyle[>..] = [];
    let styles_xml = """
        <styleSheet>
            <fonts count="1"><font><color indexed="10"/><sz val="11"/></font></fonts>
            <fills count="1"><fill><patternFill patternType="solid"><fgColor indexed="43"/></patternFill></fill></fills>
            <borders count="1"><border/></borders>
            <cellXfs count="1"><xf fontId="0" fillId="0" borderId="0" applyFont="1" applyFill="1"/></cellXfs>
        </styleSheet>
    """;
    xlsx_io::read_cell_styles(styles_xml, styles_out);
    assert(styles_out.len == 1);
    assert(styles_out[0].text_set && styles_out[0].text_rgb == 0xFF0000);
    assert(styles_out[0].fill_set && styles_out[0].fill_rgb == 0xFFFF99);
}

fn test_docx_theme_color_and_theme_fill_fallback() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl><w:tr>
            <w:tc>
                <w:tcPr><w:shd w:val="clear" w:fill="auto" w:themeFill="accent1"/></w:tcPr>
                <w:p><w:r><w:rPr><w:color w:val="auto" w:themeColor="accent2"/></w:rPr><w:t>Theme</w:t></w:r></w:p>
            </w:tc>
        </w:tr></w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 1);
    assert(doc.table_cells[0].fill_set && doc.table_cells[0].fill_rgb == 0x4472C4);
    assert(doc.table_cells[0].text_set && doc.table_cells[0].text_rgb == 0xED7D31);
}

fn test_pptx_multilevel_bullet_indentation() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"3810000\" cy=\"1905000\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:p><a:pPr lvl=\"1\"><a:buChar char=\"•\"/></a:pPr><a:r><a:t>Sub</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].text[..] == "  • Sub");
}
