import std;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import koffice_opc;

fn test_docx_txbxcontent_textbox_import() {
    var doc = writer::WriterDocument { .. };
    let para_xml = """
        <w:p><w:r><mc:AlternateContent><mc:Choice><w:drawing><wp:anchor><a:graphic><a:graphicData><wps:wsp><wps:txbx><w:txbxContent><w:p><w:r><w:t>Callout Note</w:t></w:r></w:p></w:txbxContent></wps:txbx></wps:wsp></a:graphicData></a:graphic></wp:anchor></w:drawing></mc:Choice></mc:AlternateContent></w:r></w:p>
    """;
    let bi = writer::try_import_para_textbox(para_xml, doc);
    assert(bi >= 0);
    let b = doc.blocks[bi];
    assert(b.shading_set && b.border_top_set && b.border_bottom_set && b.border_left_set && b.border_right_set);
    assert(doc.text_pool[b.text_off..b.text_off + b.text_len] == "Callout Note");
}

fn test_xlsx_font_strikethrough_parse() {
    var styles_out: xlsx::GridCellStyle[>..] = [];
    let styles_xml = """
        <styleSheet>
            <fonts count="1"><font><strike/><sz val="11"/></font></fonts>
            <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
            <borders count="1"><border/></borders>
            <cellXfs count="1"><xf fontId="0" fillId="0" borderId="0" applyFont="1"/></cellXfs>
        </styleSheet>
    """;
    xlsx_io::read_cell_styles(styles_xml, styles_out);
    assert(styles_out.len == 1 && styles_out[0].strike);
}

fn test_pptx_stroke_width_and_outer_shadow_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:solidFill><a:srgbClr val=\"EFF6FF\"/></a:solidFill><a:ln w=\"38100\"><a:solidFill><a:srgbClr val=\"2563EB\"/></a:solidFill></a:ln><a:effectLst><a:outerShdw blurRad=\"50800\" dist=\"38100\"/></a:effectLst></p:spPr></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].stroke_set && deck.elements[0].stroke_w_px == 4.0);
    assert(deck.elements[0].has_shadow);
}
