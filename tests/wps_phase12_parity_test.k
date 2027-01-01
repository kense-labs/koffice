import std;
import koffice_raster;
import koffice_pptx;
import koffice_markdown;
import koffice_surface;

fn test_combo_chart_value_labels() {
    let bars: f64[3] = [20.0, 35.0, 28.0];
    let trend: f64[3] = [25.0, 42.0, 38.0];
    var c_off = raster::Canvas { dpr: 1, .. };
    var c_on = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c_off, 280, 160, raster::hex(0xFFFFFF)));
    assert(raster::init(c_on, 280, 160, raster::hex(0xFFFFFF)));
    var sp_off = raster::ChartSpec { kind: raster::CHART_COMBO, x: 4, y: 4, width: 272, height: 152, y_max: 60.0, bg: raster::hex(0xFFFFFF), show_values: false, .. };
    var sp_on = raster::ChartSpec { kind: raster::CHART_COMBO, x: 4, y: 4, width: 272, height: 152, y_max: 60.0, bg: raster::hex(0xFFFFFF), show_values: true, .. };
    raster::chart_add_series(sp_off, raster::hex(0x2563EB), bars[..]);
    raster::chart_add_series(sp_off, raster::hex(0xEA580C), trend[..]);
    raster::chart_add_series(sp_on, raster::hex(0x2563EB), bars[..]);
    raster::chart_add_series(sp_on, raster::hex(0xEA580C), trend[..]);
    assert(raster::render_chart(c_off, sp_off));
    assert(raster::render_chart(c_on, sp_on));
    assert(raster::count_non_bg_pixels(c_on, 24, 14, 240, 130, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c_off, 24, 14, 240, 130, raster::hex(0xFFFFFF)));
}

fn test_markdown_inline_bold_and_italic_rendering() {
    var doc_plain = markdown::MdDocument { .. };
    var doc_rich = markdown::MdDocument { .. };
    let plain_src = "Hello World";
    let rich_src = "**Hello** *World*";
    assert(markdown::parse(plain_src, doc_plain));
    assert(markdown::parse(rich_src, doc_rich));
    var c_plain = raster::Canvas { dpr: 1, .. };
    var c_rich = raster::Canvas { dpr: 1, .. };
    let spec = koffice_surface::MarkdownSurfaceSpec { width: 480, height: 220, edit_mode: markdown::MODE_VISUAL, .. };
    assert(koffice_surface::render_markdown_source(c_plain, spec, doc_plain, plain_src, true));
    assert(koffice_surface::render_markdown_source(c_rich, spec, doc_rich, rich_src, true));
    let n_plain = raster::count_non_bg_pixels(c_plain, 20, 60, 420, 120, raster::hex(0xFFFFFF));
    let n_rich = raster::count_non_bg_pixels(c_rich, 20, 60, 420, 120, raster::hex(0xFFFFFF));
    assert(n_rich > 0 && n_rich != n_plain);
}

fn test_slides_chart_title_and_theme_accent() {
    var deck_notitle = pptx::PresentationDeck { .. };
    var deck_titled = pptx::PresentationDeck { .. };
    pptx::deck_init(deck_notitle);
    pptx::deck_init(deck_titled);
    deck_notitle.master.clr_scheme[0] = 0x16A34A;
    deck_titled.master.clr_scheme[0] = 0x16A34A;
    let s0 = pptx::add_slide(deck_notitle, pptx::LAYOUT_BLANK);
    let s1 = pptx::add_slide(deck_titled, pptx::LAYOUT_BLANK);
    assert(pptx::add_element(deck_notitle, s0, pptx::ELEM_CHART, 80.0, 60.0, 460.0, 280.0, "") >= 0);
    assert(pptx::add_element(deck_titled, s1, pptx::ELEM_CHART, 80.0, 60.0, 460.0, 280.0, "Revenue") >= 0);
    let e0 = deck_notitle.elements.len - 1;
    let e1 = deck_titled.elements.len - 1;
    deck_notitle.elements[e0].chart_kind = raster::CHART_LINE;
    deck_titled.elements[e1].chart_kind = raster::CHART_LINE;
    deck_notitle.elements[e0].chart_start = 0;
    deck_titled.elements[e1].chart_start = 0;
    var p1 = pptx::ColumnPoint { value: 12.0, .. };
    p1.category.append("Q1"); p1.label.append("12");
    var p2 = pptx::ColumnPoint { value: 28.0, .. };
    p2.category.append("Q2"); p2.label.append("28");
    deck_notitle.points.push(p1);
    deck_notitle.points.push(p2);
    deck_titled.points.push(p1);
    deck_titled.points.push(p2);
    deck_notitle.elements[e0].chart_end = 2;
    deck_titled.elements[e1].chart_end = 2;
    var c0 = raster::Canvas { dpr: 1, .. };
    var c1 = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c0, sp, deck_notitle));
    assert(koffice_surface::render_presentation_surface(c1, sp, deck_titled));
    assert(raster::count_non_bg_pixels(c1, 200, 120, 680, 400, raster::hex(0xFFFFFF)) !=
           raster::count_non_bg_pixels(c0, 200, 120, 680, 400, raster::hex(0xFFFFFF)));
}
