import std;
import koffice_raster;
import koffice_docx;

fn test_chart_bar_data_value_labels() {
    let vals: f64[3] = [20.0, 45.0, 30.0];
    var c_off = raster::Canvas { dpr: 1, .. };
    var c_on = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c_off, 260, 160, raster::hex(0xFFFFFF)));
    assert(raster::init(c_on, 260, 160, raster::hex(0xFFFFFF)));
    var s_off = raster::ChartSpec { kind: raster::CHART_BAR, x: 4, y: 4, width: 252, height: 152, bg: raster::hex(0xFFFFFF), show_values: false, .. };
    var s_on = raster::ChartSpec { kind: raster::CHART_BAR, x: 4, y: 4, width: 252, height: 152, bg: raster::hex(0xFFFFFF), show_values: true, .. };
    raster::chart_add_series(s_off, raster::hex(0x2563EB), vals[..]);
    raster::chart_add_series(s_on, raster::hex(0x2563EB), vals[..]);
    assert(raster::render_chart(c_off, s_off));
    assert(raster::render_chart(c_on, s_on));
    let px_off = raster::count_non_bg_pixels(c_off, 32, 20, 210, 110, raster::hex(0xFFFFFF));
    let px_on = raster::count_non_bg_pixels(c_on, 32, 20, 210, 110, raster::hex(0xFFFFFF));
    assert(px_on > px_off);
}

fn test_docx_table_tbllook_banded_rows() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = "<w:tbl><w:tblPr><w:tblLook w:firstRow=\"1\" w:noHBand=\"0\"/></w:tblPr><w:tr><w:tc><w:p><w:r><w:t>A</w:t></w:r></w:p></w:tc></w:tr></w:tbl>";
    let b = writer::import_word_table(doc, tbl_xml);
    assert(b >= 0 && doc.tables.len == 1 && doc.tables[0].banded_rows);
}
