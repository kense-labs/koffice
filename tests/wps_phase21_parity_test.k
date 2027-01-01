import std;
import koffice_xlsx;
import koffice_pptx;
import koffice_docx;
import koffice_opc;

fn test_xlsx_theme_and_tint_color_resolution() {
    var styles_out: xlsx::GridCellStyle[>..] = [];
    let styles_xml = """
        <styleSheet>
            <fonts count="1"><font><color theme="5"/><sz val="11"/></font></fonts>
            <fills count="1"><fill><patternFill patternType="solid"><fgColor theme="4" tint="0.8"/></patternFill></fill></fills>
            <borders count="1"><border/></borders>
            <cellXfs count="1"><xf fontId="0" fillId="0" borderId="0" applyFont="1" applyFill="1"/></cellXfs>
        </styleSheet>
    """;
    xlsx_io::read_cell_styles(styles_xml, styles_out);
    assert(styles_out.len == 1);
    assert(styles_out[0].text_set && styles_out[0].text_rgb == 0xED7D31);
    assert(styles_out[0].fill_set && styles_out[0].fill_rgb == 0xDAE3F3);
}

fn test_pptx_shape_dashed_outline_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:solidFill><a:srgbClr val=\"F8FAFC\"/></a:solidFill><a:ln w=\"19050\"><a:solidFill><a:srgbClr val=\"2563EB\"/></a:solidFill><a:prstDash val=\"dash\"/></a:ln></p:spPr></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].stroke_set && deck.elements[0].stroke_dashed);
}

fn test_docx_table_cell_multi_paragraph_separation() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl><w:tr>
            <w:tc><w:p><w:r><w:t>Alice</w:t></w:r></w:p><w:p><w:r><w:t>Manager</w:t></w:r></w:p></w:tc>
        </w:tr></w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 1);
    let c = doc.table_cells[0];
    assert(doc.text_pool[c.text_off..c.text_off + c.text_len] == "Alice Manager");
}
