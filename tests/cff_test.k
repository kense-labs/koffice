import kgpui;
import std;
import os;
import koffice_raster;

fn test_cff_all_bundled_cid_charstrings() {
    var data: u8[>..] = [];
    assert(read_file("assets/fonts/noto-sans-hans-regular.otf", data));
    let face = raster::parse_ttf_face(data[..]);
    assert(face.valid && face.cff_off >= 0);
    let b = data[face.cff_off..face.cff_off+face.cff_len];
    var font = raster::CffFont { .. };
    assert(raster::cff_font(b, face.num_glyphs, font));
    let gid = raster::ttf_glyph_id(face, data[..], 0x4E2D);
    assert(gid > 0 && gid < font.glyphs.count);
    let locals = raster::cff_local_subrs(b, font, gid);
    assert(locals.end >= 0);
    var edges: raster::OutlineEdge[>..] = [];
    assert(raster::decode_cff_edges(b, font, gid, 0.0, 28.0, 0.028, edges));
    assert(edges.len > 4);
    for i in font.glyphs.count {
        edges.clear();
        assert(raster::decode_cff_edges(b, font, i, 0.0, 28.0, 0.028, edges));
    }
    edges.clear();
    assert(!raster::decode_cff_edges(b, font, font.glyphs.count, 0.0, 28.0, 0.028, edges));
    var malformed = raster::CffFont { .. };
    assert(!raster::cff_font(b[..32], face.num_glyphs, malformed));
    assert(!raster::cff_font(b, face.num_glyphs - 1, malformed));
}

fn test_real_cjk_fallback_and_clip() {
    var bundle = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(bundle, "assets/fonts"));
    var c = raster::Canvas { .. };
    let white = raster::rgb(255, 255, 255);
    let black = raster::rgb(0, 0, 0);
    assert(raster::init(c, 512, 100, white));
    assert(kgpui_window::attach_fonts(c, bundle));
    let idx, gid, advance = raster::select_glyph(c, 0x4E2D, 48);
    assert(idx == 3 && gid > 0 && advance == 48);
    let text = "中文测试 字形打印";
    assert(raster::draw_text(c, 3, 5, text, 48, black) == raster::measure_canvas_text(c, text, 48));
    assert(raster::count_antialiased_pixels(c, 3, 5, 48, 60, white, black) > 32);
    assert(raster::count_non_bg_pixels(c, 3, 5, 48, 60, white) > 128);
    let ar, argid, _ = raster::select_glyph(c, 0x0627, 24);
    let he, hegid, _ = raster::select_glyph(c, 0x05D0, 24);
    assert(ar == 1 && argid > 0);
    assert(he == 2 && hegid > 0);
    let _, missing_gid, _ = raster::select_glyph(c, 0x10FFFF, 24);
    assert(missing_gid == 0);

    // A clipped vertical slice through 中 contains its centre stroke.
    assert(raster::init(c, 64, 64, white));
    assert(raster::draw_text_clipped(c, 3, 5, "中", 48, black, 24, 20, 30, 50) == 48);
    let centre = raster::count_non_bg_pixels(c, 24, 20, 6, 30, white);
    assert(centre > 40 && centre == raster::count_non_bg_pixels(c, 0, 0, 64, 64, white));
}
