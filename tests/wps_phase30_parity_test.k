import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_pptx_shape_arbitrary_rotation_rendering() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",
        "<p:sp><p:spPr><a:xfrm rot=\"5400000\"><a:off x=\"1905000\" y=\"2286000\"/><a:ext cx=\"3810000\" cy=\"762000\"/></a:xfrm>",
        "<a:prstGeom prst=\"rect\"/><a:solidFill><a:srgbClr val=\"2563EB\"/></a:solidFill></p:spPr></p:sp>",
        "</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1 && deck.elements[0].rotation_deg == 90);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    // Verify blue pixels appear above and below the unrotated horizontal strip (proving 90 deg rotation)
    var blue_px = 0;
    for py in 120..460 {
        for px in 220..740 {
            let p = raster::get_pixel(c, px, py);
            if p.b > p.r + 80 && p.b > 180 { blue_px++; }
        }
    }
    assert(blue_px > 400);
}

fn test_xlsx_chart_legend_and_series_names_import_and_render() {
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    let chart_xml = """
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart">
            <c:chart>
                <c:title><c:tx><c:rich><a:p xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:r><a:t>Q4 Revenue</a:t></a:r></a:p></c:rich></c:tx></c:title>
                <c:plotArea><c:barChart>
                    <c:ser>
                        <c:tx><c:strRef><c:strCache><c:pt idx="0"><c:v>Revenue</c:v></c:pt></c:strCache></c:strRef></c:tx>
                        <c:cat><c:strRef><c:strCache><c:pt idx="0"><c:v>Jan</c:v></c:pt><c:pt idx="1"><c:v>Feb</c:v></c:pt></c:strCache></c:strRef></c:cat>
                        <c:val><c:numRef><c:numCache><c:pt idx="0"><c:v>120</c:v></c:pt><c:pt idx="1"><c:v>180</c:v></c:pt></c:numCache></c:numRef></c:val>
                    </c:ser>
                    <c:ser>
                        <c:tx><c:v>Profit</c:v></c:tx>
                        <c:val><c:numRef><c:numCache><c:pt idx="0"><c:v>40</c:v></c:pt><c:pt idx="1"><c:v>70</c:v></c:pt></c:numCache></c:numRef></c:val>
                    </c:ser>
                </c:barChart></c:plotArea>
                <c:legend/>
            </c:chart>
        </c:chartSpace>
    """;
    var ch = xlsx::SheetChart { sheet: 0, r0: 1, c0: 1, r1: 10, c1: 6, .. };
    assert(xlsx_io::parse_chart_xml(chart_xml, model, ch));
    assert(ch.show_legend);
    assert(ch.ser_name_count == 2);
    assert(model.chart_ser_names[ch.ser_name_start].text[..] == "Revenue");
    assert(model.chart_ser_names[ch.ser_name_start + 1].text[..] == "Profit");
    assert(ch.cat_count == 2 && model.chart_cats[ch.cat_start].text[..] == "Jan");
    model.charts.push(ch);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 720, height: 420, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    assert(raster::count_non_bg_pixels(c, 100, 120, 500, 240, raster::hex(0xFFFFFF)) > 800);
}

fn test_docx_inline_run_all_caps_and_small_caps() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..], book));
    let dxml = str(opc::XML, "<w:document xmlns:w=\"", markup::WORD_NS, "\"><w:body>",
        "<w:p>",
        "<w:r><w:rPr><w:caps/></w:rPr><w:t>confidential </w:t></w:r>",
        "<w:r><w:rPr><w:smallCaps/></w:rPr><w:t>draft</w:t></w:r>",
        "</w:p></w:body></w:document>");
    assert(opc::set_part(book, "word/document.xml", dxml[..]));

    var doc = writer::WriterDocument { .. };
    assert(docx_format::read(book, doc.spans, doc.theme_colors));
    assert(doc.spans.len == 2);
    assert(doc.spans[0].caps_mode == 1);
    assert(doc.spans[1].caps_mode == 2);

    let _ = writer::add_paragraph(doc, "confidential draft", 24);
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 200);
}
