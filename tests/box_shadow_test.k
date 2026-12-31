import std;
import koffice_raster;
import koffice_raster.shadow;
import kgpui;
import koffice_pptx;
import koffice_surface;

fn test_box_shadow_mask_symmetry_and_device_scale() {
    let white = raster::hex(0xffffff);
    let black = raster::hex(0);
    var c = raster::Canvas { .. };
    for i in 2 {
        let d = i + 1;
        c.dpr = d;
        assert(raster::init(c, 120, 100, white));
        raster::box_shadow(c, 30, 30, 60, 40, 0, 0, 12, black);
        // An outer shadow neither tints the opaque interior nor bleeds outside its support.
        assert(raster::count_non_bg_pixels(c, 30*d, 30*d, 60*d, 40*d, white) == 0);
        assert(raster::count_non_bg_pixels(c, 0, 0, 10*d, 100*d, white) == 0);
        let edge = raster::get_pixel(c, 90*d, 50*d).r;
        assert(edge > 120 && edge < 145);
        var last = edge;
        for dx in 20*d {
            let a = raster::get_pixel(c, 90*d + dx, 50*d).r;
            let b = raster::get_pixel(c, 30*d - 1 - dx, 50*d).r;
            let top = raster::get_pixel(c, 60*d, 30*d - 1 - dx).r;
            assert(a == b && b == top && a >= last);
            last = a;
        }
        let middle = raster::get_pixel(c, 96*d, 50*d).r;
        assert(middle > 200 && middle < 225);
        assert(raster::get_pixel(c, 90*d, 70*d).r > edge);
    }
}

fn test_box_shadow_hard_offset_clip_and_translucent_destination() {
    var c = raster::Canvas { dpr: 2, .. };
    let clear = raster::rgba(0, 0, 0, 0);
    let tint = raster::rgba(23, 28, 42, 128);
    assert(raster::init(c, 48, 40, clear));
    raster::box_shadow_clipped(c, 10, 10, 20, 20, -8, 3, 0, tint, 5, 0, 48, 32);
    assert(raster::get_pixel(c, 9, 30).a == 0);
    let px = raster::get_pixel(c, 10, 30);
    assert(px.r == 23 && px.g == 28 && px.b == 42 && px.a == 128);
    assert(raster::get_pixel(c, 20, 30).a == 0);
    assert(raster::get_pixel(c, 20, 63).a == 128);
    assert(raster::get_pixel(c, 20, 64).a == 0);
    raster::box_shadow(c, 10, 10, 20, 20, -8, 3, 0, tint);
    assert(raster::get_pixel(c, 10, 30).a == 192);
    var before: u8[>..] = [];
    before.append(c.pixels[..]);
    raster::box_shadow(c, -80, -80, 5, 5, 0, 0, 18, tint);
    raster::box_shadow(c, 12, 12, 0, 5, 0, 0, 18, tint);
    raster::box_shadow(c, 12, 12, 5, 5, 0, 0, 18, clear);
    assert(c.pixels[..] == before[..]);
}

fn test_presentation_shadows_stage_notes_thumbnail_and_sorter() {
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    pptx::add_slide(deck, pptx::LAYOUT_BLANK);
    var c = raster::Canvas { .. };
    let spec = koffice_surface::PresentationSurfaceSpec { .. };
    assert(koffice_surface::render_presentation_surface(c, spec, deck));
    let sx, sy, sw, sh = koffice_surface::slide_stage_rect(spec, deck);
    let g = koffice_surface::slide_geometry(spec, deck);
    assert(raster::get_pixel(c, sx + sw / 2, sy + sh - 1).r == 255);
    let stage_shadow = raster::get_pixel(c, sx + sw / 2, sy + sh).r;
    assert(stage_shadow < 220);
    assert(raster::get_pixel(c, sx + sw / 2, sy + sh + 20).r > stage_shadow);
    let notes_mid = raster::get_pixel(c, g.notes_left + g.notes_width / 2, g.notes_top + g.notes_height / 2).r;
    let notes_below = raster::get_pixel(c, g.notes_left + g.notes_width / 2, g.notes_top + g.notes_height + 7).r;
    assert(notes_mid == 255);
    assert(notes_below < notes_mid);
    deck.view_mode = pptx::VIEW_SORTER;
    assert(koffice_surface::render_presentation_surface(c, spec, deck));
    assert(raster::get_pixel(c, 120, 198).r == 255);
    assert(raster::get_pixel(c, 120, 298).r < 235);
}
