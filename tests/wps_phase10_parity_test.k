import std;
import koffice_raster;

fn test_stacked_bar_total_value_labels() {
    let s1: f64[3] = [15.0, 22.0, 18.0];
    let s2: f64[3] = [10.0, 18.0, 12.0];
    var c_off = raster::Canvas { dpr: 1, .. };
    var c_on = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c_off, 260, 160, raster::hex(0xFFFFFF)));
    assert(raster::init(c_on, 260, 160, raster::hex(0xFFFFFF)));
    var sp_off = raster::ChartSpec { kind: raster::CHART_STACKED_BAR, x: 4, y: 4, width: 252, height: 152, y_max: 60.0, bg: raster::hex(0xFFFFFF), show_values: false, .. };
    var sp_on = raster::ChartSpec { kind: raster::CHART_STACKED_BAR, x: 4, y: 4, width: 252, height: 152, y_max: 60.0, bg: raster::hex(0xFFFFFF), show_values: true, .. };
    raster::chart_add_series(sp_off, raster::hex(0x2563EB), s1[..]);
    raster::chart_add_series(sp_off, raster::hex(0x16A34A), s2[..]);
    raster::chart_add_series(sp_on, raster::hex(0x2563EB), s1[..]);
    raster::chart_add_series(sp_on, raster::hex(0x16A34A), s2[..]);
    assert(raster::render_chart(c_off, sp_off));
    assert(raster::render_chart(c_on, sp_on));
    assert(raster::count_non_bg_pixels(c_on, 30, 18, 220, 120, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c_off, 30, 18, 220, 120, raster::hex(0xFFFFFF)));
}
