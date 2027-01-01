import std;
import kgpui;
import koffice_raster;
import koffice_docx;
import koffice_pptx;
import koffice_surface;

fn test_docx_omath_xml_fraction_and_radical_import() {
    var doc = writer::WriterDocument { .. };
    let frac_xml = "<w:p><m:oMath><m:f><m:num><m:r><m:t>a+b</m:t></m:r></m:num><m:den><m:r><m:t>2c</m:t></m:r></m:den></m:f></m:oMath></w:p>";
    let b1 = writer::try_import_para_math(frac_xml, doc);
    assert(b1 >= 0 && doc.blocks[b1].kind == writer::BLK_MATH);
    let t1 = doc.text_pool[doc.blocks[b1].text_off..doc.blocks[b1].text_off + doc.blocks[b1].text_len];
    assert(t1 == "a+b / 2c");

    let rad_xml = "<w:p><m:oMath><m:rad><m:e><m:r><m:t>x^2+1</m:t></m:r></m:e></m:rad></m:oMath></w:p>";
    let b2 = writer::try_import_para_math(rad_xml, doc);
    assert(b2 >= 0 && doc.blocks[b2].kind == writer::BLK_MATH);
    let t2 = doc.text_pool[doc.blocks[b2].text_off..doc.blocks[b2].text_off + doc.blocks[b2].text_len];
    assert(t2 == "sqrt(x^2+1)");
}

fn test_slides_click_animation_step_reveal() {
    var deck = pptx::PresentationDeck { view_mode: pptx::VIEW_SLIDESHOW, play_progress: 100, active_slide: 0, anim_step: 0, .. };
    deck.slides.push(pptx::SlideItem { id: 1, bg_override: true, bg_rgb: 0xFFFFFF, .. });
    deck.elements.push(pptx::SlideElement {
        id: 7, slide_index: 0, kind: pptx::ELEM_SHAPE, x: 100.0, y: 100.0, w: 400.0, h: 200.0, fill_rgb: 0xEF4444, ..
    });
    deck.animations.push(pptx::SlideAnimation {
        slide_index: 0, element_id: 7, effect: pptx::ANIM_ENTRANCE_FADE, trigger: pptx::TRIG_ON_CLICK, duration_ms: 300,
    });
    var c = raster::Canvas { dpr: 1, .. };
    let spec = koffice_surface::PresentationSurfaceSpec { width: 320, height: 180, .. };
    // Before click (anim_step == 0): red shape is hidden, center pixel stays white
    assert(koffice_surface::render_presentation_surface(c, spec, deck));
    assert(raster::get_pixel(c, 100, 66).g > 240);
    // After click (anim_step == 1): red shape is revealed
    deck.anim_step = 1;
    assert(koffice_surface::render_presentation_surface(c, spec, deck));
    assert(raster::get_pixel(c, 100, 66).r > 200 && raster::get_pixel(c, 100, 66).g < 100);
}
