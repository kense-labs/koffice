import std;
import kgpui;
import koffice_raster;
import koffice_pptx;
import koffice_surface;

fn test_writer_omml_math_fraction_and_radical() {
    var c = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c, 160, 80, raster::hex(0xFFFFFF)));
    koffice_surface::draw_math_block(c, "a+b / c", 16, raster::hex(0x111827), 10, 12, 0, 150, 76);
    assert(raster::count_non_bg_pixels(c, 40, 10, 80, 40, raster::hex(0xFFFFFF)) >= 20);

    var c2 = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c2, 160, 60, raster::hex(0xFFFFFF)));
    koffice_surface::draw_math_block(c2, "sqrt(x+1)", 16, raster::hex(0x111827), 10, 14, 0, 150, 56);
    assert(raster::count_non_bg_pixels(c2, 30, 12, 100, 32, raster::hex(0xFFFFFF)) >= 25);
}

fn test_slides_wipe_and_zoom_transition_frames() {
    var deck = pptx::PresentationDeck { view_mode: pptx::VIEW_SLIDESHOW, play_progress: 50, active_slide: 0, .. };
    deck.slides.push(pptx::SlideItem { id: 1, transition: pptx::TRANS_WIPE, bg_override: true, bg_rgb: 0x2563EB, .. });
    var c = raster::Canvas { dpr: 1, .. };
    let spec = koffice_surface::PresentationSurfaceSpec { width: 320, height: 180, .. };
    assert(koffice_surface::render_presentation_surface(c, spec, deck));
    // Left half revealed (blue), right half masked by dark slideshow backdrop
    assert(raster::get_pixel(c, 40, 90).b > 180);
    assert(raster::get_pixel(c, 280, 90).b < 40);

    deck.slides[0].transition = pptx::TRANS_ZOOM;
    assert(koffice_surface::render_presentation_surface(c, spec, deck));
    // Center is blue, outer edge is dark backdrop
    assert(raster::get_pixel(c, 160, 90).b > 180);
    assert(raster::get_pixel(c, 10, 10).b < 40);
}
