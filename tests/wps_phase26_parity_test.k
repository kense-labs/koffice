import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_docx_table_width_pct_and_alignment() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tblPr><w:tblW w:w="3000" w:type="pct"/><w:jc w:val="center"/></w:tblPr>
            <w:tr><w:tc><w:p><w:r><w:t>Summary</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.tables.len == 1);
    assert(doc.tables[0].width_pct == 60 && doc.tables[0].tbl_align == 1);
}

fn test_pptx_flowchart_preset_shapes_import_and_render() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:prstGeom prst=\"leftArrow\"/><a:solidFill><a:srgbClr val=\"2563EB\"/></a:solidFill></p:spPr></p:sp>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"2100000\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:prstGeom prst=\"hexagon\"/><a:solidFill><a:srgbClr val=\"16A34A\"/></a:solidFill></p:spPr></p:sp>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"4100000\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:prstGeom prst=\"parallelogram\"/><a:solidFill><a:srgbClr val=\"EA580C\"/></a:solidFill></p:spPr></p:sp>",
        "</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 3);
    assert(deck.elements[0].shape_geom == 9);
    assert(deck.elements[1].shape_geom == 12);
    assert(deck.elements[2].shape_geom == 13);
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    assert(raster::count_non_bg_pixels(c, 200, 120, 680, 400, raster::hex(0xFFFFFF)) > 500);
}

fn test_xlsx_three_color_scale_heatmap_rendering() {
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_num(10.0)));
    assert(formula::set_cell_value(calc, 0, 2, 1, formula::val_num(90.0)));
    model.cond_formats.push(xlsx::CondFormatRule {
        sheet: 0, r0: 1, c0: 1, r1: 2, c1: 1, kind: xlsx::CF_COLOR_SCALE, threshold: 100.0, fill_set: true, fill_rgb: 0x63BE7B, ..
    });
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 320, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    assert(raster::count_non_bg_pixels(c, 80, 160, 260, 120, raster::hex(0xFFFFFF)) > 400);
}
