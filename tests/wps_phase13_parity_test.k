import std;
import koffice_raster;
import koffice_markdown;
import koffice_surface;

fn test_negative_bar_label_placement_below_bar() {
    let vals: f64[3] = [30.0, -15.0, 20.0];
    var c_off = raster::Canvas { dpr: 1, .. };
    var c_on = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c_off, 280, 180, raster::hex(0xFFFFFF)));
    assert(raster::init(c_on, 280, 180, raster::hex(0xFFFFFF)));
    var sp_off = raster::ChartSpec { kind: raster::CHART_BAR, x: 4, y: 4, width: 272, height: 172, y_max: 40.0, bg: raster::hex(0xFFFFFF), show_values: false, .. };
    var sp_on = raster::ChartSpec { kind: raster::CHART_BAR, x: 4, y: 4, width: 272, height: 172, y_max: 40.0, bg: raster::hex(0xFFFFFF), show_values: true, .. };
    raster::chart_add_series(sp_off, raster::hex(0x2563EB), vals[..]);
    raster::chart_add_series(sp_on, raster::hex(0x2563EB), vals[..]);
    assert(raster::render_chart(c_off, sp_off));
    assert(raster::render_chart(c_on, sp_on));
    // Lower half of plot area contains the negative bar and its bottom-placed label
    assert(raster::count_non_bg_pixels(c_on, 95, 110, 90, 58, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c_off, 95, 110, 90, 58, raster::hex(0xFFFFFF)));
}

fn test_markdown_inline_strikethrough_rendering() {
    var doc_plain = markdown::MdDocument { .. };
    var doc_strike = markdown::MdDocument { .. };
    let plain_src = "deprecated";
    let strike_src = "~~deprecated~~";
    assert(markdown::parse(plain_src, doc_plain));
    assert(markdown::parse(strike_src, doc_strike));
    var c_plain = raster::Canvas { dpr: 1, .. };
    var c_strike = raster::Canvas { dpr: 1, .. };
    let spec = koffice_surface::MarkdownSurfaceSpec { width: 420, height: 200, edit_mode: markdown::MODE_VISUAL, .. };
    assert(koffice_surface::render_markdown_source(c_plain, spec, doc_plain, plain_src, true));
    assert(koffice_surface::render_markdown_source(c_strike, spec, doc_strike, strike_src, true));
    let n_plain = raster::count_non_bg_pixels(c_plain, 20, 60, 360, 100, raster::hex(0xFFFFFF));
    let n_strike = raster::count_non_bg_pixels(c_strike, 20, 60, 360, 100, raster::hex(0xFFFFFF));
    assert(n_strike > n_plain);
}
