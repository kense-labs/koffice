import std;
import koffice_pptx;
import koffice_docx;
import koffice_xlsx;
import koffice_opc;

fn test_pptx_shape_gradient_scheme_and_horizontal_angle() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let theme = """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:themeElements><a:clrScheme name="Grad"><a:accent1><a:srgbClr val="1D4ED8"/></a:accent1><a:accent2><a:srgbClr val="0D9488"/></a:accent2></a:clrScheme></a:themeElements></a:theme>
    """;
    assert(opc::set_part(book, "ppt/theme/theme1.xml", theme));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"3810000\" cy=\"952500\"/></a:xfrm><a:gradFill><a:gsLst><a:gs pos=\"0\"><a:schemeClr val=\"accent1\"/></a:gs><a:gs pos=\"100000\"><a:schemeClr val=\"accent2\"/></a:gs></a:gsLst><a:lin ang=\"0\"/></a:gradFill></p:spPr></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    let el = deck.elements[0];
    assert(el.fill_gradient && el.fill_grad_horiz && el.fill_rgb == 0x1D4ED8 && el.fill_rgb2 == 0x0D9488);
}

fn test_docx_paragraph_bottom_border_thickness() {
    var doc = writer::WriterDocument { .. };
    doc.blocks.push(writer::DocBlock { kind: writer::BLK_PARA, .. });
    let para_xml = """
        <w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="24" w:color="1E293B"/></w:pBdr></w:pPr><w:r><w:t>Header</w:t></w:r></w:p>
    """;
    var styles: writer::StyleVisual[>..] = [];
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, 0, para_xml, styles[..], rules[..], counters);
    assert(doc.blocks[0].border_bottom_set && doc.blocks[0].border_bottom_px == 4);
}

fn test_xlsx_tabcolor_theme_palette_resolution() {
    var pal = xlsx_io::default_xlsx_theme_palette();
    pal[4] = 0x0F766E;
    var model = xlsx::SpreadsheetModel { .. };
    var styles: xlsx::GridCellStyle[>..] = [];
    let sheet_xml = "<worksheet><sheetPr><tabColor theme=\"4\"/></sheetPr><sheetData/></worksheet>";
    assert(xlsx_io::read_sheet_visuals(sheet_xml, model, 0, styles[..], pal));
    assert(model.tab_colors.len == 1 && model.tab_colors[0].rgb == 0x0F766E);
}
