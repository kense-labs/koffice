import std;
import kgpui;
import koffice_pptx;
import koffice_raster;
import koffice_surface;

fn test_stroke_rounded_rect_symmetry_and_hollow_center() {
    for i in 2 {
        let d = i + 1;
        var c = raster::Canvas { dpr: d, .. };
        assert(raster::init(c, 64, 36, raster::hex(0xffffff)));
        raster::stroke_rounded_rect(c, 6, 4, 52, 28, 8, 1, raster::hex(0x2563eb));
        // Hollow interior stays pure white
        assert(raster::get_pixel(c, 32 * d, 18 * d).r == 255);
        assert(raster::get_pixel(c, 32 * d, 18 * d).g == 255);
        assert(raster::get_pixel(c, 32 * d, 18 * d).b == 255);
        // 4-corner symmetry + smooth AA pixels
        var partial = 0;
        for y in 9 * d {
            for x in 9 * d {
                let p_tl = raster::get_pixel(c, 6 * d + x, 4 * d + y).r;
                let p_tr = raster::get_pixel(c, 58 * d - 1 - x, 4 * d + y).r;
                let p_bl = raster::get_pixel(c, 6 * d + x, 32 * d - 1 - y).r;
                assert(p_tl == p_tr);
                assert(p_tl == p_bl);
                if p_tl > 37 && p_tl < 255 { partial++; }
            }
        }
        assert(partial >= 4 * d);
    }
}

fn test_pt_to_px_zoomed_continuous_96dpi() {
    assert(raster::pt_to_px_zoomed(12, 100) == 16);
    assert(raster::pt_to_px_zoomed(18, 100) == 24);
    assert(raster::pt_to_px_zoomed(24, 100) == 32);
    assert(raster::pt_to_px_zoomed(12, 150) == 24);
    assert(raster::pt_to_px_zoomed(12, 50) == 8);
    assert(raster::pt_to_px_zoomed(12, 100) < raster::pt_to_px_zoomed(15, 100));
    assert(raster::pt_to_px_zoomed(15, 100) < raster::pt_to_px_zoomed(18, 100));
}

fn test_bezier_ellipse_and_dashed_stroke() {
    var c = raster::Canvas { dpr: 2, .. };
    assert(raster::init(c, 64, 64, raster::hex(0xffffff)));
    var ep = raster::Path2D { .. };
    assert(raster::path_ellipse(ep, 32.0, 32.0, 20.0, 14.0, 12));
    assert(raster::fill_path(c, ep, raster::hex(0x1e293b), raster::FILL_NONZERO));
    // Center is filled, corners outside ellipse remain white
    assert(raster::get_pixel(c, 64, 64).r < 50);
    assert(raster::get_pixel(c, 4, 4).r == 255);
    // Dashed line produces both lit and gap pixels along the horizontal span
    var dp = raster::Path2D { .. };
    assert(raster::path_move_to(dp, 6.0, 56.0));
    assert(raster::path_line_to(dp, 58.0, 56.0));
    assert(raster::stroke_path_styled(c, dp, 2.0, raster::hex(0xdc2626),
        raster::CAP_BUTT, raster::JOIN_MITER, 6.0, 4.0));
    var lit = 0;
    var gap = 0;
    for x in 12..116 {
        let px = raster::get_pixel(c, x, 112);
        if px.r > 200 && px.g < 100 { lit++; }
        if px.r == 255 && px.g == 255 && px.b == 255 { gap++; }
    }
    assert(lit >= 20);
    assert(gap >= 12);
}

fn test_chevron_and_stacked_area_charts() {
    var c = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c, 220, 140, raster::hex(0xffffff)));
    raster::draw_chevron(c, 16.0, 16.0, 4.0, raster::CHEVRON_DOWN, 1.35, raster::hex(0x334155));
    var ch_hits = 0;
    for y in 10..24 {
        for x in 10..24 {
            if raster::get_pixel(c, x, y).r < 250 { ch_hits++; }
        }
    }
    assert(ch_hits >= 8);

    var sspec = raster::ChartSpec { kind: raster::CHART_STACKED_BAR, x: 40, y: 10, width: 160, height: 110, .. };
    let s1: f64[3] = [10.0, 20.0, 15.0];
    let s2: f64[3] = [5.0, 12.0, 8.0];
    raster::chart_add_series(sspec, raster::hex(0x2563eb), s1[..]);
    raster::chart_add_series(sspec, raster::hex(0x16a34a), s2[..]);
    assert(raster::render_chart(c, sspec));

    var aspec = raster::ChartSpec { kind: raster::CHART_AREA, x: 40, y: 10, width: 160, height: 110, .. };
    raster::chart_add_series(aspec, raster::hex(0xea580c), s1[..]);
    assert(raster::render_chart(c, aspec));

    var scspec = raster::ChartSpec { kind: raster::CHART_SCATTER, x: 40, y: 10, width: 160, height: 110, .. };
    let sc1: f64[4] = [4.0, 9.0, 14.0, 21.0];
    raster::chart_add_series(scspec, raster::hex(0x9333ea), sc1[..]);
    assert(raster::render_chart(c, scspec));

    var dspec = raster::ChartSpec { kind: raster::CHART_DONUT, x: 10, y: 10, width: 140, height: 120, .. };
    let ds1: f64[3] = [45.0, 35.0, 20.0];
    raster::chart_add_series(dspec, raster::hex(0x2563eb), ds1[..]);
    assert(raster::render_chart(c, dspec));

    var cbspec = raster::ChartSpec { kind: raster::CHART_COMBO, x: 10, y: 10, width: 160, height: 110, .. };
    raster::chart_add_series(cbspec, raster::hex(0x2563eb), s1[..]);
    raster::chart_add_series(cbspec, raster::hex(0xea580c), s2[..]);
    assert(raster::render_chart(c, cbspec));

    var rdspec = raster::ChartSpec { kind: raster::CHART_RADAR, x: 10, y: 10, width: 140, height: 120, .. };
    let rvals: f64[5] = [80.0, 65.0, 90.0, 70.0, 85.0];
    raster::chart_add_series(rdspec, raster::hex(0x16a34a), rvals[..]);
    assert(raster::render_chart(c, rdspec));

    var wfspec = raster::ChartSpec { kind: raster::CHART_WATERFALL, x: 10, y: 10, width: 160, height: 110, .. };
    let wfvals: f64[4] = [100.0, 35.0, -25.0, 20.0];
    raster::chart_add_series(wfspec, raster::hex(0x2563eb), wfvals[..]);
    assert(raster::render_chart(c, wfspec));

    raster::stroke_double_rect(c, 2, 2, 30, 20, 3, raster::hex(0x475569));
    assert(raster::render_sparkline(c, 10, 110, 80, 18, rvals[..], raster::hex(0x2563eb), false));
    assert(raster::render_sparkline(c, 100, 110, 80, 18, rvals[..], raster::hex(0x16a34a), true));

    var rrp = raster::Path2D { .. };
    assert(raster::path_rounded_rect(rrp, 4.0, 4.0, 48.0, 28.0, 6.0, 8));
    assert(raster::stroke_path_styled(c, rrp, 1.5, raster::hex(0x2563eb),
        raster::CAP_ROUND, raster::JOIN_ROUND, 4.0, 3.0));

    // ECMA-376 OOXML tint/shade color transforms
    let base = raster::rgb(100, 100, 200);
    let same = raster::apply_ooxml_tint_shade(base, 100, 100);
    assert(same.r == 100 && same.g == 100 && same.b == 200);
    let darker = raster::apply_ooxml_tint_shade(base, 100, 50);
    assert(darker.r == 50 && darker.g == 50 && darker.b == 100);
    let lighter = raster::apply_ooxml_tint_shade(base, 50, 100);
    assert(lighter.r > 170 && lighter.b > 220);
}

fn test_cjk_kinsoku_and_formula_intellisense() {
    assert(koffice_surface::is_kinsoku_no_start("。"));
    assert(koffice_surface::is_kinsoku_no_start("，"));
    assert(koffice_surface::is_kinsoku_no_start("）"));
    assert(!koffice_surface::is_kinsoku_no_start("中"));
    assert(koffice_surface::is_kinsoku_no_end("（"));
    assert(koffice_surface::is_kinsoku_no_end("“"));
    assert(!koffice_surface::is_kinsoku_no_end("。"));

    assert(koffice_surface::formula_tooltip_hint("=SUM(A1:A5)") == "SUM(number1, [number2], ...)");
    assert(koffice_surface::formula_tooltip_hint("=vlookup(A1,B1:C9,2,0)") == "VLOOKUP(lookup_value, table_array, col_index, [range_lookup])");
    assert(koffice_surface::formula_tooltip_hint("plain text") == "");

    let np1, r0, c0, r1, c1 = koffice_surface::parse_formula_ref("=SUM($B$2:$D$5)+A1", 5);
    assert(np1 == 14 && r0 == 1 && c0 == 1 && r1 == 4 && c1 == 3);
    let np2, sr0, sc0, sr1, sc1 = koffice_surface::parse_formula_ref("=SUM($B$2:$D$5)+A1", 16);
    assert(np2 == 18 && sr0 == 0 && sc0 == 0 && sr1 == 0 && sc1 == 0);

    var pf: u8[>..] = [];
    koffice_surface::expand_page_fields("第 {PAGE} 页 / 共 {NUMPAGES} 页", 2, 5, pf);
    assert(pf[..] == "第 2 页 / 共 5 页");

    assert(word_fonts::face("仿宋_GB2312") == 3);
    assert(word_fonts::face("方正小标宋简体") == 3);
    assert(word_fonts::face("微软雅黑") == 3);
    assert(word_fonts::face("Calibri") == 0);
    assert(word_fonts::face("Times New Roman") == 0);

    // CJK adjacent punctuation optical compression (标点挤压)
    assert(raster::cjk_punct_compress_px(0x3002, 0x201C, 20) == -7); // 。“
    assert(raster::cjk_punct_compress_px(0xFF0C, 0xFF08, 20) == -7); // ，（
    assert(raster::cjk_punct_compress_px(0x4E2D, 0x6587, 20) == 0);  // 中文

    // TrueType Format 0 `kern` binary-search parser
    var kf = raster::TtfFace { valid: true, units_per_em: 1000, kern_off: 0, kern_len: 24, .. };
    let kbytes: u8[24] = [
        0, 0, 0, 1,       // version=0, nTables=1
        0, 0, 0, 20,      // subtable version=0, length=20
        0, 1,             // coverage: format=0, horizontal=1
        0, 1,             // nPairs=1
        0, 6, 0, 0, 0, 0, // searchRange, entrySelector, rangeShift
        0, 10, 0, 20,     // left_gid=10, right_gid=20
        0xFF, 0x38        // value = -200 font units -> -4px at 20px
    ];
    assert(raster::ttf_kern_px(kf, kbytes[..], 10, 20, 20) == -4);
    assert(raster::ttf_kern_px(kf, kbytes[..], 10, 21, 20) == 0);

    // Writer double underline & superscript/subscript run rendering
    var rc = raster::Canvas { dpr: 1, .. };
    assert(raster::init(rc, 160, 60, raster::hex(0xFFFFFF)));
    let _ = koffice_surface::draw_document_run(rc, "H", 4, -1, 16, raster::hex(0x111827), false, 0, 10, 16, 0, 0, 160, 60, true, 0);
    let _ = koffice_surface::draw_document_run(rc, "2", 0, -1, 16, raster::hex(0x111827), false, 0, 26, 16, 0, 0, 160, 60, false, 2);
    let _ = koffice_surface::draw_document_run(rc, "+", 0, -1, 16, raster::hex(0x111827), false, 0, 42, 16, 0, 0, 160, 60, false, 1);
    // Double underline draws at y=16+16+2=34 and y=34+2=36
    assert(raster::get_pixel(rc, 12, 34).r < 100);
    assert(raster::get_pixel(rc, 12, 36).r < 100);

    // Slides linear gradient background + star5 / homePlate / callout preset shapes + arrow connector
    var deck = pptx::PresentationDeck { .. };
    deck.slides.push(pptx::SlideItem { id: 1, bg_override: true, bg_rgb: 0x0F172A, bg_gradient: true, bg_rgb2: 0x1E40AF, .. });
    deck.elements.push(pptx::SlideElement { id: 1, slide_index: 0, kind: pptx::ELEM_SHAPE, shape_geom: 6, x: 40.0, y: 40.0, w: 120.0, h: 120.0, fill_rgb: 0xF59E0B, .. });
    deck.elements.push(pptx::SlideElement { id: 2, slide_index: 0, kind: pptx::ELEM_SHAPE, shape_geom: 7, x: 200.0, y: 60.0, w: 160.0, h: 80.0, fill_rgb: 0x10B981, .. });
    deck.elements.push(pptx::SlideElement { id: 3, slide_index: 0, kind: pptx::ELEM_SHAPE, shape_geom: 8, x: 400.0, y: 60.0, w: 180.0, h: 100.0, fill_rgb: 0xFFFFFF, .. });
    deck.elements.push(pptx::SlideElement { id: 4, slide_index: 0, kind: pptx::ELEM_LINE, shape_geom: 2, x: 100.0, y: 300.0, w: 300.0, h: 40.0, fill_rgb: 0xEF4444, .. });
    var sc = raster::Canvas { dpr: 1, .. };
    assert(raster::init(sc, 320, 180, raster::hex(0x000000)));
    koffice_surface::slide_card(sc, deck, 0, 0, 0, 320, 180, kgpui_theme::palette(kgpui_theme::SURFACE_PRESENTATION, kgpui_theme::THEME_LIGHT));
    // Top of gradient is darker than bottom of gradient
    assert(raster::get_pixel(sc, 2, 2).b < raster::get_pixel(sc, 2, 175).b);

    // Wavy underline primitive (spellcheck / <w:u w:val="wave"/>)
    var wc = raster::Canvas { dpr: 1, .. };
    assert(raster::init(wc, 64, 24, raster::hex(0xFFFFFF)));
    raster::draw_wavy_underline(wc, 8, 12, 40, raster::hex(0xEF4444));
    assert(raster::count_non_bg_pixels(wc, 8, 10, 40, 5, raster::hex(0xFFFFFF)) >= 30);
}
