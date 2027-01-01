import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_xlsx_chart_custom_series_srgb_colors() {
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    let chart_xml = """
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
            <c:chart>
                <c:plotArea><c:barChart>
                    <c:ser>
                        <c:tx><c:v>Teal</c:v></c:tx>
                        <c:spPr><a:solidFill><a:srgbClr val="0F766E"/></a:solidFill></c:spPr>
                        <c:val><c:numRef><c:numCache><c:pt idx="0"><c:v>80</c:v></c:pt><c:pt idx="1"><c:v>120</c:v></c:pt></c:numCache></c:numRef></c:val>
                    </c:ser>
                    <c:ser>
                        <c:tx><c:v>Crimson</c:v></c:tx>
                        <c:spPr><a:solidFill><a:srgbClr val="DC2626"/></a:solidFill></c:spPr>
                        <c:val><c:numRef><c:numCache><c:pt idx="0"><c:v>60</c:v></c:pt><c:pt idx="1"><c:v>100</c:v></c:pt></c:numCache></c:numRef></c:val>
                    </c:ser>
                </c:barChart></c:plotArea>
                <c:legend/>
            </c:chart>
        </c:chartSpace>
    """;
    var ch = xlsx::SheetChart { sheet: 0, r0: 1, c0: 1, r1: 10, c1: 6, .. };
    assert(xlsx_io::parse_chart_xml(chart_xml, model, ch));
    assert(ch.series_rgb_set[0] && ch.series_rgb[0] == 0x0F766E);
    assert(ch.series_rgb_set[1] && ch.series_rgb[1] == 0xDC2626);
    model.charts.push(ch);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 720, height: 420, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    var red_px = 0;
    for py in 120..360 {
        for px in 100..600 {
            let p = raster::get_pixel(c, px, py);
            if p.r > p.g + 80 && p.r > 180 { red_px++; }
        }
    }
    assert(red_px > 200);
}

fn test_pptx_bodypr_insets_import_and_render() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp>",
        "<p:spPr><a:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"3810000\" cy=\"1524000\"/></a:xfrm><a:prstGeom prst=\"roundRect\"/><a:solidFill><a:srgbClr val=\"F8FAFC\"/></a:solidFill></p:spPr>",
        "<p:txBody><a:bodyPr anchor=\"t\" lIns=\"228600\" rIns=\"228600\" tIns=\"114300\" bIns=\"114300\"/><a:p><a:r><a:rPr sz=\"1800\"/><a:t>Padded Card</a:t></a:r></a:p></p:txBody>",
        "</p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].pad_l == 24 && deck.elements[0].pad_r == 24);
    assert(deck.elements[0].pad_t == 12 && deck.elements[0].pad_b == 12);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    assert(raster::count_non_bg_pixels(c, 120, 100, 720, 420, raster::hex(0xFFFFFF)) > 500);
}

fn test_docx_table_cell_custom_border_color_and_double_bottom() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tr><w:tc>
                <w:tcPr>
                    <w:tcBorders>
                        <w:bottom w:val="double" w:sz="12" w:color="1D4ED8"/>
                    </w:tcBorders>
                </w:tcPr>
                <w:p><w:r><w:t>Total Revenue</w:t></w:r></w:p>
            </w:tc></w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 1);
    assert(doc.table_cells[0].border_rgb_set && doc.table_cells[0].border_rgb == 0x1D4ED8);
    assert(doc.table_cells[0].bottom_double && doc.table_cells[0].bottom_thick);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    var blue_px = 0;
    for py in 120..320 {
        for px in 80..720 {
            let p = raster::get_pixel(c, px, py);
            if p.b > p.r + 80 && p.b > 160 { blue_px++; }
        }
    }
    assert(blue_px > 200);
}
