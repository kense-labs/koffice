import std;
import koffice_raster;
import kgpui;
import kgpui.native_host;

fn test_truetype_glyf_4x4_aa_vector_outlines_and_compound_glyphs() {
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb, "assets/fonts"));
    assert(fb.latin_face.valid && fb.latin_face.loca_off >= 0 && fb.latin_face.glyf_off >= 0);

    var c = raster::Canvas { .. };
    let bg = raster::rgb(255, 255, 255);
    let fg = raster::rgb(0x17, 0x17, 0x17);
    assert(raster::init(c, 360, 80, bg));
    assert(raster::attach_ttf_font(c, fb.latin_bytes[..]));

    // Render curved & compound Latin glyphs at 28px using true TrueType quadratic Bezier outlines!
    let w = raster::draw_text(c, 12, 16, "KOffice GA Café 2026", 28, fg);
    assert(w > 120);

    // Must produce BOTH crisp solid interior pixels AND genuine intermediate anti-aliased edge pixels!
    let non_bg = raster::count_non_bg_pixels(c, 8, 8, 340, 64, bg);
    let aa_px = raster::count_antialiased_pixels(c, 8, 8, 340, 64, bg, fg);
    assert(non_bg > 600);
    assert(aa_px > 120);

    // BiDi RTL detection & visual run reordering
    assert(raster::is_rtl_codepoint(0x0627)); // Arabic Alef
    assert(raster::is_rtl_codepoint(0x05D0)); // Hebrew Alef
    assert(!raster::is_rtl_codepoint('A'));
    var rev: u8[>..] = [];
    raster::rtl_reorder_run("ABC", rev);
    assert(rev[..] == "CBA");
}

fn test_kgpui_native_rgba_pack_and_headless_gpu_probe() {
    var c = raster::Canvas { .. };
    assert(raster::init(c, 32, 24, raster::rgb(0x28, 0x64, 0xE8)));
    var tight: u8[>..] = [];
    assert(kgpui_native::canvas_to_tight_rgba(c, tight));
    assert(tight.len == 32 * 24 * 4);
    assert(tight[0] == 0x28 && tight[1] == 0x64 && tight[2] == 0xE8 && tight[3] == 255);

    var drv: u8[>..] = [];
    let ok_gpu = kgpui_native::probe_headless_gpu(64, 64, drv);
    assert(ok_gpu && drv.len > 0);
}
