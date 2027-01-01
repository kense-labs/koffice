import std;
import kgpui;
import koffice_raster;
import koffice_pptx;
import koffice_surface;

fn test_chart_line_and_hbar_data_value_labels() {
    let vals: f64[3] = [15.0, 40.0, 28.0];
    let kinds: i64[2] = [raster::CHART_LINE, raster::CHART_AREA];
    for k in kinds {
        var c_off = raster::Canvas { dpr: 1, .. };
        var c_on = raster::Canvas { dpr: 1, .. };
        assert(raster::init(c_off, 260, 160, raster::hex(0xFFFFFF)));
        assert(raster::init(c_on, 260, 160, raster::hex(0xFFFFFF)));
        var s_off = raster::ChartSpec { kind: k, x: 4, y: 4, width: 252, height: 152, bg: raster::hex(0xFFFFFF), show_values: false, .. };
        var s_on = raster::ChartSpec { kind: k, x: 4, y: 4, width: 252, height: 152, bg: raster::hex(0xFFFFFF), show_values: true, .. };
        raster::chart_add_series(s_off, raster::hex(0x2563EB), vals[..]);
        raster::chart_add_series(s_on, raster::hex(0x2563EB), vals[..]);
        assert(raster::render_chart(c_off, s_off));
        assert(raster::render_chart(c_on, s_on));
        assert(raster::count_non_bg_pixels(c_on, 30, 18, 220, 120, raster::hex(0xFFFFFF)) >
               raster::count_non_bg_pixels(c_off, 30, 18, 220, 120, raster::hex(0xFFFFFF)));
    }
}

fn test_slides_table_header_uses_theme_accent() {
    var deck = pptx::PresentationDeck { .. };
    deck.master.clr_scheme[0] = 0x16A34A; // Green theme accent1
    deck.slides.push(pptx::SlideItem { id: 1, .. });
    deck.elements.push(pptx::SlideElement {
        id: 1, slide_index: 0, kind: pptx::ELEM_TABLE, x: 80.0, y: 80.0, w: 600.0, h: 240.0,
        text: "ColA\tColB\nVal1\tVal2", ..
    });
    var c = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c, 320, 180, raster::hex(0xFFFFFF)));
    koffice_surface::slide_card(c, deck, 0, 0, 0, 320, 180, kgpui_theme::palette(kgpui_theme::SURFACE_PRESENTATION, kgpui_theme::THEME_LIGHT));
    // Header row pixel should reflect theme green accent1 (0x16A34A)
    let p = raster::get_pixel(c, 40, 35);
    assert(p.g > 140 && p.r < 50);
}
