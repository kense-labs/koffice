import std;
import koffice_raster;

fn test_unified_rounded_legend_across_bar_combo_radar() {
    let kinds: i64[3] = [raster::CHART_BAR, raster::CHART_COMBO, raster::CHART_RADAR];
    for kind in kinds {
        var c = raster::Canvas { dpr: 1, .. };
        assert(raster::init(c, 260, 160, raster::hex(0xFFFFFF)));
        var spec = raster::ChartSpec { kind: kind, x: 4, y: 4, width: 252, height: 152, bg: raster::hex(0xFFFFFF), .. };
        let s1: f64[4] = [12.0, 28.0, 22.0, 35.0];
        let s2: f64[4] = [18.0, 15.0, 30.0, 24.0];
        raster::chart_add_series(spec, raster::hex(0x2563EB), s1[..]);
        raster::chart_add_series(spec, raster::hex(0xEA580C), s2[..]);
        assert(raster::render_chart(c, spec));
        assert(raster::get_pixel(c, 36, 145).b > 180);
        assert(raster::get_pixel(c, 54, 145).r > 180);
    }
}
