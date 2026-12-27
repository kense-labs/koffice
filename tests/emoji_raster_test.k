import std;
import koffice_raster;
import kgpui;

fn test_emoji_shaping_and_measurement() {
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb,"assets/fonts"));
    var c = raster::Canvas { .. };
    let bg = raster::hex(0xffffff);
    let fg = raster::hex(0x111111);
    assert(raster::init(c,360,96,bg));
    assert(!raster::add_emoji_font(c,fb.emoji_bytes[..64]));
    assert(c.fonts.len == 0);
    assert(kgpui_window::attach_fonts(c,fb));
    let i,gid,advance = raster::select_glyph(c,0x1f469,32);
    assert(i == 4 && gid > 0 && advance == 41);
    let run = c.fonts[i];
    let joined,skip = raster::emoji_match(run,fb.emoji_bytes[..],0x1f469,"‍💻B");
    assert(joined == 1455 && skip == 2);
    let missing,none = raster::emoji_match(run,fb.emoji_bytes[..],0x1f469,"‍B");
    assert(missing == 0 && none == 0);
    assert(raster::measure_canvas_text(c,"👩💻",32) == 2*advance);
    assert(raster::measure_canvas_text(c,"👩‍💻",32) == advance);
    assert(raster::measure_canvas_text(c,"👩🏽‍💻",32) == advance);
    assert(raster::measure_canvas_text(c,"1️⃣",32) == advance);
    assert(raster::measure_canvas_text(c,"‍️",32) == 0);
    assert(raster::measure_canvas_text(c,"🇨🇳🇺🇸",32) == 2*advance);
    assert(raster::measure_canvas_text(c,"👨‍👩‍👧‍👦❤️‍🔥",32) == 2*advance);
    assert(raster::measure_canvas_text(c,"👩‍B",32) == advance+raster::measure_canvas_text(c,"B",32));
    let mixed = raster::measure_canvas_text(c,"A中文👩‍💻B",32);
    assert(mixed == raster::measure_canvas_text(c,"A中文B",32)+advance);
    assert(raster::draw_text(c,0,0,"👩‍💻",32,fg) == advance);
    assert(raster::count_antialiased_pixels(c,0,0,advance,48,bg,fg) > 30);
    assert(raster::draw_text(c,0,48,"A中文👩‍💻B",32,fg) == mixed);
}

fn test_emoji_component_bounds() {
    assert(!raster::emoji_components_fit(1,2,0));
    assert(!raster::emoji_components_fit(10,10,0));
    assert(!raster::emoji_components_fit(3,2,0));
    assert(!raster::emoji_components_fit(3,4,3));
    assert(raster::emoji_components_fit(9,9,8));
}
