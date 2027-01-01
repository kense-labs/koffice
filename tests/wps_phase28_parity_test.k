import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_docx_inline_run_font_size_and_theme_color() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..], book));
    let dxml = str(opc::XML, "<w:document xmlns:w=\"", markup::WORD_NS, "\"><w:body>",
        "<w:p><w:r><w:t>Score: </w:t></w:r>",
        "<w:r><w:rPr><w:sz w:val=\"36\"/><w:color w:themeColor=\"accent1\"/></w:rPr><w:t>98%</w:t></w:r>",
        "</w:p></w:body></w:document>");
    assert(opc::set_part(book, "word/document.xml", dxml[..]));

    var doc = writer::WriterDocument { .. };
    doc.theme_colors[4] = 0x0F766E;
    assert(docx_format::read(book, doc.spans, doc.theme_colors));
    assert(doc.spans.len == 1);
    assert(doc.spans[0].size_px == 24);
    assert(doc.spans[0].rgb_set && doc.spans[0].rgb == 0x0F766E);

    let _ = writer::add_paragraph(doc, "Score: 98%", 28);
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 200);
}

fn test_xlsx_gradient_fill_and_pattern_fill_import() {
    let styles_xml = """
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <fonts count="1"><font><sz val="11"/></font></fonts>
            <fills count="3">
                <fill><patternFill patternType="none"/></fill>
                <fill><patternFill patternType="gray125"/></fill>
                <fill><gradientFill degree="90"><stop position="0"><color theme="4"/></stop><stop position="1"><color rgb="FFFFFFFF"/></stop></gradientFill></fill>
            </fills>
            <borders count="1"><border/></borders>
            <cellXfs count="3">
                <xf fontId="0" fillId="0" borderId="0"/>
                <xf fontId="0" fillId="1" borderId="0" applyFill="1"/>
                <xf fontId="0" fillId="2" borderId="0" applyFill="1"/>
            </cellXfs>
        </styleSheet>
    """;
    var pal = xlsx_io::default_xlsx_theme_palette();
    pal[4] = 0x0F766E;
    var styles: xlsx::GridCellStyle[>..] = [];
    xlsx_io::read_cell_styles(styles_xml, styles, pal);
    assert(styles.len == 3);
    assert(styles[1].fill_set && styles[1].fill_rgb == 0xF1F5F9);
    assert(styles[2].fill_set && styles[2].fill_rgb == 0x0F766E);

    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_text("Subtotal")));
    assert(formula::set_cell_value(calc, 0, 2, 1, formula::val_text("Banner")));
    xlsx::set_grid_cell_style(model, 0, 1, 1, styles[1]);
    xlsx::set_grid_cell_style(model, 0, 2, 1, styles[2]);
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 320, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    assert(raster::count_non_bg_pixels(c, 80, 140, 260, 120, raster::hex(0xFFFFFF)) > 400);
}

fn test_pptx_line_stroke_color_and_flip_direction() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",
        "<p:cxnSp><p:spPr><a:xfrm flipH=\"1\" flipV=\"1\"><a:off x=\"952500\" y=\"952500\"/><a:ext cx=\"3810000\" cy=\"1905000\"/></a:xfrm>",
        "<a:prstGeom prst=\"line\"/><a:ln w=\"38100\"><a:solidFill><a:srgbClr val=\"DC2626\"/></a:solidFill><a:tailEnd type=\"triangle\"/></a:ln></p:spPr></p:cxnSp>",
        "</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].kind == pptx::ELEM_LINE);
    assert(deck.elements[0].stroke_set && deck.elements[0].stroke_rgb == 0xDC2626);
    assert(deck.elements[0].flip_h && deck.elements[0].flip_v);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    assert(raster::count_non_bg_pixels(c, 160, 120, 680, 400, raster::hex(0xFFFFFF)) > 200);
}
