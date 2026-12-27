import std;
import koffice_docx;
import koffice_raster;
import kgpui;
import koffice_surface;

fn check_document_hit(spec: koffice_surface::DocumentSurfaceSpec, doc: const writer::WriterDocument&,
                      x: i64, y: i64, paragraph: i64, offset: i64) {
    let p, pos = koffice_surface::document_hit(spec, doc, x, y);
    assert(p == paragraph && pos == offset);
}

fn test_document_hit_nearest_cluster_and_empty_paragraph() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Cursor", "Li");
    writer::add_paragraph(doc, "A中é👩‍💻B", 24);
    writer::add_paragraph(doc, "", 24);
    writer::add_table_block(doc, "Table", 100, 0);
    let spec = koffice_surface::DocumentSurfaceSpec { zoom_pct: 100, .. };
    // At 100% A4 starts at (243,139), with 96px margins on both axes.
    let x = 339;
    let y = 235;
    check_document_hit(spec, doc, x, y, 1, 0);
    check_document_hit(spec, doc, x + 5, y, 1, 1);
    check_document_hit(spec, doc, x + 14, y, 1, 1);
    check_document_hit(spec, doc, x + 16, y, 1, 4);
    check_document_hit(spec, doc, x + 29, y, 1, 4);
    check_document_hit(spec, doc, x + 31, y, 1, 7);
    // Without fonts the two pictographs advance 14px each, the joiner zero.
    let fallback = raster::Canvas { .. };
    assert(raster::measure_canvas_text(fallback,"👩‍💻",14) == 28);
    check_document_hit(spec, doc, x + 51, y, 1, 7);
    check_document_hit(spec, doc, x + 52, y, 1, 18);
    check_document_hit(spec, doc, x + 53, y, 1, 18);
    check_document_hit(spec, doc, x + 57, y, 1, 18);
    check_document_hit(spec, doc, x + 300, y + 23, 1, 19);
    check_document_hit(spec, doc, x + 300, y + 24, 2, 0);
    check_document_hit(spec, doc, x, y + 48, 0, 0);
    check_document_hit(spec, doc, x - 1, y, 0, 0);
    check_document_hit(spec, doc, x, y - 1, 0, 0);
    check_document_hit(spec, doc, 941, y, 0, 0);
    check_document_hit(spec, doc, 1280, y, 0, 0);
    check_document_hit(spec, doc, x, 795, 0, 0);
}

fn test_document_caret_and_selection_grapheme_boundaries_with_fonts() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "标注", "Li");
    let text = "W中é👩‍💻B";
    writer::add_paragraph(doc, text, 24);
    writer::add_paragraph(doc, "", 24);
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb, "assets/fonts"));
    var c = raster::Canvas { dpr: 2, .. };
    assert(kgpui_window::attach_fonts(c, fb));
    var spec = koffice_surface::DocumentSurfaceSpec { zoom_pct: 100, theme_mode: kgpui_theme::THEME_DARK, .. };
    let x = 339;
    let y = 235;
    let a = x + raster::measure_canvas_text(c, text[..4], 14);
    let b = x + raster::measure_canvas_text(c, text[..18], 14);
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    let p, pos = koffice_surface::document_hit_canvas(c, spec, doc, b, y);
    assert(p == 1 && pos == 18);
    for dx in b - a {
        let para, byte_pos = koffice_surface::document_hit_canvas(c, spec, doc, a + dx, y + 2);
        assert(para == 1 && (byte_pos == 4 || byte_pos == 7 || byte_pos == 18));
    }
    assert(koffice_surface::render_document_surface(c, spec, doc));
    var original: u8[>..] = [];
    original.append(c.pixels[..]);
    spec.anchor_byte = 4;
    spec.caret_byte = 18;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(c.pixels[..] == original[..]);
    spec.caret_paragraph = 1;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    let row = (y + 23) * 2;
    assert(raster::get_pixel(c, (a - 1) * 2, row).r == 255);
    assert(raster::get_pixel(c, a * 2, row).r < 255);
    assert(raster::get_pixel(c, (b - 1) * 2, row).r < 255);
    assert(raster::count_non_bg_pixels(c, b * 2, y * 2, 2, 48, pal.blue) == 0);
    assert(raster::get_pixel(c, b * 2 + 2, row).r == 255);
    // A stale offset in the combining sequence snaps to its first byte.
    spec.anchor_byte = 18;
    spec.caret_byte = 6;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::count_non_bg_pixels(c, a * 2, y * 2, 2, 48, pal.blue) == 0);
    assert(raster::get_pixel(c, b * 2, row).r == 255);
    spec.caret_paragraph = 2;
    spec.anchor_byte = 0;
    spec.caret_byte = 0;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::count_non_bg_pixels(c, x * 2, (y + 24) * 2, 2, 48, pal.blue) == 0);
}

fn test_document_hit_scroll_zoom_review_and_clip() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Pages", "Li");
    writer::add_paragraph(doc, "First", 24);
    writer::add_page_break(doc);
    writer::add_heading(doc, 1, "Second");
    var spec = koffice_surface::DocumentSurfaceSpec {
        zoom_pct: 100, scroll_y: 1151, show_review_pane: true, show_ruler: true,
        caret_paragraph: 3, ribbon_collapsed: true, ..
    };
    // A collapsed ribbon is 36px tall, the ruler is 24px, and the page gap is 28px.
    let x = 183;
    let y = 184;
    check_document_hit(spec, doc, x, y, 3, 0);
    check_document_hit(spec, doc, x + 220, y + 20, 3, 6);
    check_document_hit(spec, doc, x, 46, 0, 0);
    check_document_hit(spec, doc, 1050, y, 0, 0);
    var c = raster::Canvas { .. };
    assert(koffice_surface::render_document_surface(c, spec, doc));
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    assert(raster::count_non_bg_pixels(c, x, y, 1, 40, pal.blue) == 0);
    spec.scroll_y += 140;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::count_non_bg_pixels(c, x, 60, 1, 24, pal.blue) == 0);
    assert(raster::get_pixel(c, x, 59).r != pal.blue.r);
    check_document_hit(spec, doc, x, 59, 0, 0);
    check_document_hit(spec, doc, x, 60, 3, 0);
    spec = koffice_surface::DocumentSurfaceSpec { width: 375, zoom_pct: 125, .. };
    check_document_hit(spec, doc, 132, 251, 1, 0);
    spec.show_review_pane = true;
    check_document_hit(spec, doc, 132, 251, 0, 0);
}
