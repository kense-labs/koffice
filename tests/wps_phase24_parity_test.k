import std;
import koffice_pptx;
import koffice_docx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_pptx_nofill_hollow_shape_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:noFill/><a:ln><a:solidFill><a:srgbClr val=\"DC2626\"/></a:solidFill></a:ln></p:spPr></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].fill_alpha == 0 && deck.elements[0].stroke_set && deck.elements[0].stroke_rgb == 0xDC2626);
}

fn test_docx_custom_word_theme1_palette() {
    var doc = writer::WriterDocument { .. };
    let theme_xml = """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:themeElements><a:clrScheme name="Brand"><a:accent1><a:srgbClr val="7C3AED"/></a:accent1></a:clrScheme></a:themeElements></a:theme>
    """;
    writer::read_word_theme_palette(theme_xml, doc.theme_colors);
    assert(doc.theme_colors[4] == 0x7C3AED);
    let tbl_xml = """
        <w:tbl><w:tr><w:tc><w:tcPr><w:shd w:val="clear" w:fill="auto" w:themeFill="accent1"/></w:tcPr><w:p><w:r><w:t>Brand</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 1 && doc.table_cells[0].fill_set && doc.table_cells[0].fill_rgb == 0x7C3AED);
}

fn test_xlsx_negative_red_data_bar_rendering() {
    var model_plain = xlsx::SpreadsheetModel { .. };
    var model_bar = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_num(-40.0)));
    model_bar.cond_formats.push(xlsx::CondFormatRule {
        sheet: 0, r0: 1, c0: 1, r1: 1, c1: 1, kind: xlsx::CF_DATA_BAR, threshold: 100.0, fill_set: true, fill_rgb: 0x2563EB, ..
    });
    var c0 = raster::Canvas { dpr: 1, .. };
    var c1 = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 320, .. };
    assert(koffice_surface::render_spreadsheet_surface(c0, sp, model_plain, calc));
    assert(koffice_surface::render_spreadsheet_surface(c1, sp, model_bar, calc));
    assert(raster::count_non_bg_pixels(c1, 80, 160, 260, 100, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c0, 80, 160, 260, 100, raster::hex(0xFFFFFF)));
}
