import std;
import koffice_raster;
import koffice_docx;

fn test_multi_series_chart_legend_swatches() {
    var c = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c, 260, 160, raster::hex(0xFFFFFF)));
    var spec = raster::ChartSpec { kind: raster::CHART_LINE, x: 4, y: 4, width: 252, height: 152, bg: raster::hex(0xFFFFFF), .. };
    let s1: f64[3] = [10.0, 25.0, 18.0];
    let s2: f64[3] = [14.0, 19.0, 30.0];
    raster::chart_add_series(spec, raster::hex(0x2563EB), s1[..]);
    raster::chart_add_series(spec, raster::hex(0xEA580C), s2[..]);
    assert(raster::render_chart(c, spec));
    // Verify both legend color swatches rendered at bottom strip (y = 4 + 152 - 13 = 143)
    assert(raster::get_pixel(c, 21, 146).b > 180);
    assert(raster::get_pixel(c, 45, 146).r > 180);
}

fn test_docx_table_repeat_header_import() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = "<w:tbl><w:tr><w:trPr><w:tblHeader/></w:trPr><w:tc><w:p><w:r><w:t>H1</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>V1</w:t></w:r></w:p></w:tc></w:tr></w:tbl>";
    let b = writer::import_word_table(doc, tbl_xml);
    assert(b >= 0 && doc.tables.len == 1 && doc.tables[0].repeat_header);
    assert(doc.blocks[b].repeat_header_height == 32);
}
