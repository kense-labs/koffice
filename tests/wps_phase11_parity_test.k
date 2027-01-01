import std;
import koffice_raster;
import koffice_docx;
import koffice_pptx;

fn test_waterfall_value_labels() {
    let vals: f64[4] = [30.0, 15.0, -8.0, 12.0];
    var c_off = raster::Canvas { dpr: 1, .. };
    var c_on = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c_off, 280, 160, raster::hex(0xFFFFFF)));
    assert(raster::init(c_on, 280, 160, raster::hex(0xFFFFFF)));
    var sp_off = raster::ChartSpec { kind: raster::CHART_WATERFALL, x: 4, y: 4, width: 272, height: 152, bg: raster::hex(0xFFFFFF), show_values: false, .. };
    var sp_on = raster::ChartSpec { kind: raster::CHART_WATERFALL, x: 4, y: 4, width: 272, height: 152, bg: raster::hex(0xFFFFFF), show_values: true, .. };
    raster::chart_add_series(sp_off, raster::hex(0x2563EB), vals[..]);
    raster::chart_add_series(sp_on, raster::hex(0x2563EB), vals[..]);
    assert(raster::render_chart(c_off, sp_off));
    assert(raster::render_chart(c_on, sp_on));
    assert(raster::count_non_bg_pixels(c_on, 24, 14, 240, 130, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c_off, 24, 14, 240, 130, raster::hex(0xFFFFFF)));
}

fn test_docx_table_cell_valign_import() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl><w:tr>
        <w:tc><w:tcPr><w:vAlign w:val="top"/></w:tcPr><w:p><w:r><w:t>Top</w:t></w:r></w:p></w:tc>
        <w:tc><w:tcPr><w:vAlign w:val="bottom"/></w:tcPr><w:p><w:r><w:t>Bottom</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>Default</w:t></w:r></w:p></w:tc>
        </w:tr></w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 3);
    assert(doc.table_cells[0].v_align == 0);
    assert(doc.table_cells[1].v_align == 2);
    assert(doc.table_cells[2].v_align == 1);
}

fn test_slide_import_multi_series_chart() {
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    let sid = pptx::add_slide(deck, pptx::LAYOUT_BLANK);
    assert(pptx::add_element(deck, sid, pptx::ELEM_CHART, 40.0, 40.0, 400.0, 240.0, "") >= 0);
    let chart_xml = """
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart">
        <c:chart><c:plotArea><c:barChart><c:barDir val="col"/>
            <c:ser>
                <c:cat><c:strRef><c:strCache><c:ptCount val="2"/><c:pt idx="0"><c:v>Q1</c:v></c:pt><c:pt idx="1"><c:v>Q2</c:v></c:pt></c:strCache></c:strRef></c:cat>
                <c:val><c:numRef><c:numCache><c:ptCount val="2"/><c:pt idx="0"><c:v>10</c:v></c:pt><c:pt idx="1"><c:v>20</c:v></c:pt></c:numCache></c:numRef></c:val>
            </c:ser>
            <c:ser>
                <c:cat><c:strRef><c:strCache><c:ptCount val="2"/><c:pt idx="0"><c:v>Q1</c:v></c:pt><c:pt idx="1"><c:v>Q2</c:v></c:pt></c:strCache></c:strRef></c:cat>
                <c:val><c:numRef><c:numCache><c:ptCount val="2"/><c:pt idx="0"><c:v>5</c:v></c:pt><c:pt idx="1"><c:v>12</c:v></c:pt></c:numCache></c:numRef></c:val>
            </c:ser>
        </c:barChart></c:plotArea></c:chart>
        </c:chartSpace>
    """;
    slide_import::read_columns(chart_xml, deck, 0);
    assert(deck.elements[0].chart_end - deck.elements[0].chart_start == 2);
    assert(deck.points[0].value == 10.0 && deck.points[1].value == 20.0);
}
