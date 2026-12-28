import std;
import koffice_docx;
import koffice_docx.format_runs;
import koffice_grapheme;
import koffice_layout;
import koffice_raster;
import kgpui;
import koffice_surface;

fn test_document_wrapping_words_newlines_and_graphemes() {
    let c = raster::Canvas { .. };
    var lines: koffice_surface::DocumentLine[>..] = [];
    // Fallback metrics are 8px per Latin glyph, 5px per space at 14px.
    assert(koffice_surface::document_wrap(c, "abc def", 1, 48, 14, lines));
    assert(lines.len == 2 && lines[0].count == 4 && lines[1].first == 4);
    assert(lines[0].soft_wrap && !lines[1].soft_wrap);
    lines.clear();
    assert(koffice_surface::document_wrap(c, "中\r\n文\n", 1, 80, 14, lines));
    assert(lines.len == 3 && lines[0].count == 3 && lines[1].first == 5);
    assert(!lines[0].soft_wrap && lines[2].first == 9 && lines[2].count == 0);
    lines.clear();
    // Even a single cluster wider than the body is emitted exactly once.
    let text = "中👩‍💻é文";
    assert(koffice_surface::document_wrap(c, text, 4, 1, 14, lines));
    var stops: i64[>..] = [];
    grapheme::offsets(text, stops);
    assert(lines.len == 4 && stops.len == 5);
    for i in lines.len {
        assert(lines[i].paragraph == 4 && lines[i].first == stops[i]);
        assert(lines[i].count == stops[i + 1] - stops[i]);
    }
}

fn test_document_wrapped_selection_caret_and_second_page_hit() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Pages", "Li");
    doc.section.width_px = 240;  // 48px text area, six fallback glyphs.
    doc.section.height_px = 240; // Two 24px lines per page.
    writer::add_paragraph(doc, "ABCDEFGHIJKLMN", 24);
    writer::add_paragraph(doc, "Next", 24);
    doc.spans.push(docx_format::Span { paragraph: 1, first: 4, count: 5, flags: 12, .. });
    var c = raster::Canvas { .. };
    var layout_result = layout::LayoutResult { .. };
    var lines: koffice_surface::DocumentLine[>..] = [];
    var spec = koffice_surface::DocumentSurfaceSpec {
        zoom_pct: 100, caret_paragraph: 1, caret_byte: 9, anchor_byte: 4, ..
    };
    assert(koffice_surface::document_text_layout(c, spec, doc, lines, layout_result));
    assert(lines.len == 4 && layout_result.pages.len == 2);
    assert(lines[1].first == 6 && lines[2].first == 12 && lines[3].paragraph == 2);
    assert(layout_result.placements[2].page_index == 1);
    let x = 616;
    let y = 235;
    let p1, b1 = koffice_surface::document_hit(spec, doc, x + 24, y + 26);
    let p2, b2 = koffice_surface::document_hit(spec, doc, x + 8, y + 269);
    let p3, b3 = koffice_surface::document_hit(spec, doc, x + 8, y + 293);
    assert(p1 == 1 && b1 == 9);
    assert(p2 == 1 && b2 == 13);
    assert(p3 == 2 && b3 == 1);
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::get_pixel(c, x + 31, y + 22).r == 255);
    assert(raster::get_pixel(c, x + 32, y + 22).r < 255);
    assert(raster::get_pixel(c, x + 23, y + 46).r < 255);
    assert(raster::get_pixel(c, x + 25, y + 46).r == 255);
    assert(raster::count_non_bg_pixels(c, x + 24, y + 24, 1, 24, pal.blue) == 0);
    assert(raster::count_non_bg_pixels(c, x + 32, y + 16, 16, 1, pal.page_ink) == 0);
    assert(raster::count_non_bg_pixels(c, x, y + 24 + 9, 24, 1, pal.page_ink) == 0);
    // The insertion point at a shared soft break must be painted only once.
    spec.caret_byte = 6;
    spec.anchor_byte = 6;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::count_non_bg_pixels(c, x, y + 24, 1, 24, pal.blue) == 0);
    assert(raster::get_pixel(c, x + 47, y + 22).r == 255);
    writer::doc_init(doc, "New", "Li");
    assert(doc.spans.len == 0);
}

fn test_document_synthetic_styles_dpr_and_unchanged_metrics() {
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb, "assets/fonts"));
    var c = raster::Canvas { dpr: 2, .. };
    assert(kgpui_window::attach_fonts(c, fb));
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Style", "Li");
    let text = "Hello世界";
    writer::add_paragraph(doc, text, 24);
    let spec = koffice_surface::DocumentSurfaceSpec { width: 900, height: 400, zoom_pct: 100, .. };
    let x = 149;
    let y = 227;
    let word_end = x + raster::measure_canvas_text(c, text[..5], 14);
    let end = x + raster::measure_canvas_text(c, text, 14);
    let bg = raster::hex(0xffffff);
    let ink = raster::hex(0x20232b);
    assert(koffice_surface::render_document_surface(c, spec, doc));
    let regular = raster::count_non_bg_pixels(c, x*2, y*2, (end - x)*2, 48, bg);
    var plain: u8[>..] = [];
    plain.append(c.pixels[..]);
    doc.spans.push(docx_format::Span { paragraph: 1, first: 0, count: 5, flags: 1, .. });
    doc.spans.push(docx_format::Span { paragraph: 1, first: 5, count: 6, flags: 1, .. });
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::count_non_bg_pixels(c, x*2, y*2, (end - x)*2, 48, bg) > regular);
    doc.spans[0].flags = 2;
    doc.spans[1].flags = 2;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(c.pixels[..] != plain[..]);
    doc.spans[0].flags = 4;
    doc.spans[1].flags = 8;
    assert(koffice_surface::render_document_surface(c, spec, doc));
    assert(raster::count_non_bg_pixels(c, x*2, (y+16)*2, (word_end-x)*2, 2, ink) == 0);
    assert(raster::count_non_bg_pixels(c, word_end*2, (y+9)*2, (end-word_end)*2, 2, ink) == 0);
    let p, offset = koffice_surface::document_hit_canvas(c, spec, doc, word_end, y + 9);
    assert(p == 1 && offset == 5);
}

fn test_selected_face_drives_pixels_wrap_caret_and_hit_testing() {
    var c = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(c,fonts));
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"Family","Li");
    let text = "MMMMMMMMMMMMMMMM";
    writer::add_paragraph(doc,text,24);
    let spec = koffice_surface::DocumentSurfaceSpec { width:900, height:400, zoom_pct:100, .. };
    assert(koffice_surface::render_document_surface(c,spec,doc));
    var before: u8[>..] = [];
    before.append(c.pixels[..]);
    doc.spans.push(docx_format::Span { paragraph:1, first:0, count:8, family:"Noto Sans S Chinese", .. });
    let slot = word_fonts::face_at(doc.spans[..],1,7);
    assert(slot == 3 && word_fonts::face_at(doc.spans[..],1,8) == -1);
    assert(word_fonts::selected(doc.spans[..],1,8,0) == 1 && word_fonts::selected(doc.spans[..],1,0,9) == -1);
    let face,_,_ = raster::select_glyph(c,'M',14,slot);
    assert(face == slot);
    let fallback,_,_ = raster::select_glyph(c,0x4e2d,14,1);
    assert(fallback == 3);
    assert(koffice_surface::render_document_surface(c,spec,doc) && before[..] != c.pixels[..]);
    let width = raster::measure_canvas_text(c,text[..8],14,slot);
    var lines: koffice_surface::DocumentLine[>..] = [];
    assert(koffice_surface::wrap_styled(c,text,1,width,14,lines,doc.spans[..]));
    assert(lines.len >= 2 && lines[0].count == 8 && lines[1].first == 8);
    let anchor,head = koffice_surface::document_selection(c,text,14,8,0,doc.spans[..],lines[0]);
    assert(anchor == width && head == 0);
    let p,offset = koffice_surface::document_hit_canvas(c,spec,doc,149+width,236);
    assert(p == 1 && offset == 8);
}
