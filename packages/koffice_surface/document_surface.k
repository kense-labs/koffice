namespace koffice_surface;
import std;
import koffice_raster;
import koffice_layout;
import kgpui;
import koffice_docx;
import koffice_grapheme;
import .office_ribbon;
import .word_tabs;
import .proofing;
import .word_fonts;

struct DocumentSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_ruler: bool = false,
    show_review_pane: bool = false,
    contextual_tab: i64 = 0,
    zoom_pct: i64 = 90,
    scroll_y: i64 = 0,
    english: bool = false,
    dirty: bool = false,
    proofing_enabled: bool = false,
    proofing_focus: i64 = 0,
    // Paragraphs are one-based. Zero deliberately paints no editing affordances.
    caret_paragraph: i64 = 0,
    caret_byte: i64 = 0,
    anchor_byte: i64 = 0,
    ribbon_scroll: i64 = 0,
    ribbon_tab: i64 = 0,
    ribbon_first: i64 = 0,
}

fn document_word_count(doc: const writer::WriterDocument&) -> i64 {
    var words = 0;
    for b in doc.blocks {
        var in_word = false;
        each_utf8(doc.text_pool[b.text_off..b.text_off + b.text_len]) { cp =>
            if cp >= 0x3400 && cp <= 0x9fff {
                words++;
                in_word = false;
            } else if cp <= 32 || cp == 0x3000 {
                in_word = false;
            } else {
                if !in_word { words++; }
                in_word = true;
            }
        }
    }
    return words;
}

// One geometry model serves the renderer and pointer events. KGPUI positions are
// logical pixels, including when the backing surface uses a 2x device scale.
struct DocumentGeometry {
    pane_w: i64,
    canvas_w: i64,
    content_right: i64,
    ruler_h: i64,
    gap: i64,
    zoom: i64,
    pw: i64,
    ph: i64,
    px: i64,
    scroll: i64,
    first: i64,
    left: i64,
    right: i64,
    top: i64,
    bottom: i64,
}

fn document_geometry(spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&, pages: i64) -> DocumentGeometry {
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let pane_w = if spec.show_review_pane && spec.width >= 960 { 312 } else { 0 };
    let canvas_w = spec.width - pane_w;
    let ruler_h = if spec.show_ruler && lo.workspace.h > 64 { 24 } else { 0 };
    let gap = if spec.width >= 960 { 28 } else { 20 };
    let z = clamp(spec.zoom_pct, 10, 400);
    // Center the zoomed border box before snapping its two edges. Keep
    // half-hundredths of a logical pixel through the centering division.
    let scaled_width = doc.section.width_px * z;
    let origin = max(12 * 200, canvas_w * 100 - scaled_width);
    let px = (origin + 100) / 200;
    let pw = max(1, (origin + 2 * scaled_width + 100) / 200 - px);
    let ph = max(1, (doc.section.height_px * z + 50) / 100);
    let scroll = clamp(spec.scroll_y, 0, max(0, pages * (ph + gap) + ruler_h + gap - lo.workspace.h));
    let first = min(pages - 1, scroll / (ph + gap));
    let ml = doc.section.margin_left * z / 100;
    let right = px + pw - doc.section.margin_right * z / 100;
    let wy = lo.workspace.y + ruler_h;
    // A narrow review pane overlays the page instead of changing its origin.
    let edge = if spec.show_review_pane { max(0, spec.width - 312) } else { spec.width };
    return DocumentGeometry {
        pane_w: pane_w, canvas_w: canvas_w, content_right: min(edge, right),
        ruler_h: ruler_h, gap: gap, zoom: z, pw: pw, ph: ph, px: px, scroll: scroll,
        first: first, left: px + ml, right: right, top: wy, bottom: lo.status_bar.y,
    };
}

fn document_page_y(g: DocumentGeometry, page: i64) -> i64 {
    return g.top + g.gap + page * (g.ph + g.gap) - g.scroll;
}

fn document_font_size(g: DocumentGeometry, kind: i64, level: i64 = 1) -> i64 {
    let size = if kind != writer::BLK_HEADING { 14 } else if level == 2 { 17 } else if level == 3 { 16 } else { 21 };
    return clamp((size * g.zoom + 50) / 100, 6, 96);
}

fn document_line(g: DocumentGeometry, pl: layout::Placement, mt: i64, b: writer::DocBlock, first: bool) -> i64, i64, i64 {
    // Margins participate in pagination but do not extend the caret or hit area.
    let before = if first { b.space_before_px } else { 0 };
    let top = document_page_y(g, pl.page_index) + (mt + (pl.y as i64) + before) * g.zoom / 100;
    let height = max(1, b.height_px * g.zoom / 100);
    return top, height, document_font_size(g,b.kind,b.heading_level);
}

// Byte intervals are relative to the paragraph, excluding explicit line separators.
// At a soft break the shared caret stop belongs to the start of the following line.
struct DocumentLine {
    paragraph: i64,
    first: i64,
    count: i64,
    soft_wrap: bool = false,
}

fn document_wrap(c: const raster::Canvas&, text: const u8[:], paragraph: i64, width: i64,
                 size: i64, lines: DocumentLine[>..]&) -> bool {
    let empty: docx_format::Span[>..] = [];
    return wrap_styled(c,text,paragraph,width,size,lines,empty[..]);
}

fn wrap_styled(c: const raster::Canvas&, text: const u8[:], paragraph: i64, width: i64,
               size: i64, lines: DocumentLine[>..]&, spans: const docx_format::Span[:]) -> bool {
    var stops: i64[>..] = [];
    grapheme::offsets(text, stops);
    var start = 0;
    var best = 0;
    var pen = 0;
    var i = 0;
    while i + 1 < stops.len {
        if lines.len >= layout::MAX_BLOCKS { return false; }
        let a = stops[i];
        let b = stops[i + 1];
        let ch = text[a];
        if ch == '\n' || ch == '\r' {
            lines.push(DocumentLine { paragraph: paragraph, first: stops[start], count: a - stops[start], .. });
            i++;
            start = i;
            best = i;
            pen = 0;
            continue;
        }
        let advance = raster::measure_canvas_text(c,text[a..b],size,word_fonts::face_at(spans,paragraph,a));
        if pen + advance > width && i > start {
            // Wrap at the previous word boundary, falling back to a single
            // grapheme for an oversized token or a very narrow column.
            let end = if best > start { best } else { i };
            lines.push(DocumentLine { paragraph: paragraph, first: stops[start],
                count: stops[end] - stops[start], soft_wrap: true });
            i = end;
            start = end;
            best = end;
            pen = 0;
            continue;
        }
        pen += advance;
        i++;
        if ch == ' ' || ch == '\t' || ch == '-' || ch >= 0xe3 { best = i; }
    }
    if lines.len >= layout::MAX_BLOCKS { return false; }
    lines.push(DocumentLine { paragraph: paragraph, first: stops[start], count: text.len - stops[start], .. });
    return true;
}

fn document_text_layout(c: const raster::Canvas&, spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&,
                        lines: DocumentLine[>..]&, result: layout::LayoutResult&) -> bool {
    lines.clear();
    let g = document_geometry(spec, doc, 1);
    let width = max(1, g.right - g.left);
    var blocks: layout::Block[>..] = [];
    var page_break = false;
    for i in doc.blocks.len {
        let b = doc.blocks[i];
        if b.kind == writer::BLK_PAGE_BREAK { page_break = true; continue; }
        let first = lines.len;
        if b.kind == writer::BLK_TABLE {
            lines.push(DocumentLine { paragraph: i + 1, first: 0, count: b.text_len, .. });
        } else {
            let text = doc.text_pool[b.text_off..b.text_off + b.text_len];
            if !wrap_styled(c,text,i+1,width,document_font_size(g,b.kind,b.heading_level),lines,doc.spans[..]) { return false; }
        }
        let n = lines.len - first;
        for j in n {
            blocks.push(layout::Block {
                id: first + j, height: writer::line_extent(b,j == 0,j == n-1),
                break_before: page_break && j == 0, keep_together: b.keep_together,
                keep_with_next: b.keep_with_next && j == n - 1,
                flow_id: if n > 1 { i + 1 } else { 0 }, flow_index: j, flow_count: n,
                repeat_header_height: b.repeat_header_height, ..
            });
        }
        page_break = false;
    }
    let section = doc.section;
    let metrics = layout::PageMetrics {
        width: section.width_px, height: section.height_px,
        margin_top: section.margin_top, margin_right: section.margin_right,
        margin_bottom: section.margin_bottom, margin_left: section.margin_left, ..
    };
    return layout::paginate(metrics, blocks[..], 0, 1, result);
}

fn document_hit_canvas(c: const raster::Canvas&, spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&,
                       x: i64, y: i64) -> i64, i64 {
    if x < 0 || x >= spec.width || y < 0 || y >= spec.height { return 0, 0; }
    var result = layout::LayoutResult { .. };
    var lines: DocumentLine[>..] = [];
    if !document_text_layout(c, spec, doc, lines, result) { return 0, 0; }
    let g = document_geometry(spec, doc, max(1, result.pages.len));
    if x < g.left || x >= g.content_right || y < g.top || y >= g.bottom { return 0, 0; }
    for pl in result.placements {
        if pl.page_index < g.first { continue; }
        let line = lines[pl.block_id];
        let b = doc.blocks[line.paragraph - 1];
        let top, height, size = document_line(g,pl,doc.section.margin_top,b,line.first == 0);
        if top > y { break; }
        if y >= top + height || y >= document_page_y(g, pl.page_index) + g.ph { continue; }
        if b.kind != writer::BLK_PARA && b.kind != writer::BLK_HEADING { return 0, 0; }
        let off = b.text_off + line.first;
        let txt = doc.text_pool[off..off + line.count];
        var stops: i64[>..] = [];
        grapheme::offsets(txt, stops);
        var pen = g.left;
        var prev = 0;
        for stop in stops {
            if stop == 0 { continue; }
            let advance = raster::measure_canvas_text(c,txt[prev..stop],size,word_fonts::face_at(doc.spans[..],line.paragraph,line.first+prev));
            if (x - pen) * 2 < advance { return line.paragraph, line.first + prev; }
            pen += advance;
            prev = stop;
        }
        return line.paragraph, line.first + txt.len;
    }
    return 0, 0;
}

fn document_hit(spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&, x: i64, y: i64) -> i64, i64 {
    // Hit testing before a font bundle is attached uses the rasterizer's fallback advances.
    let fallback = raster::Canvas { .. };
    return document_hit_canvas(fallback, spec, doc, x, y);
}

// Snap stale offsets to preceding cluster boundaries before slicing the UTF-8 text.
fn document_selection(c: const raster::Canvas&, text: const u8[:], size: i64, anchor: i64, caret: i64,
                      spans: const docx_format::Span[:], line: DocumentLine) -> i64, i64 {
    var stops: i64[>..] = [];
    grapheme::offsets(text,stops);
    var a = 0;
    var b = 0;
    var prev = 0;
    var pen = 0;
    for stop in stops {
        if stop == 0 { continue; }
        if stop > anchor && stop > caret { break; }
        pen += raster::measure_canvas_text(c,text[prev..stop],size,word_fonts::face_at(spans,line.paragraph,line.first+prev));
        if stop <= anchor { a = pen; }
        if stop <= caret { b = pen; }
        prev = stop;
    }
    return a,b;
}

fn draw_document_run(c: raster::Canvas&, txt: const u8[:], flags: i64, face: i64, size: i64, ink: raster::Rgba,
                     x: i64, y: i64, left: i64, top: i64, right: i64, bottom: i64) -> i64 {
    let advance = raster::draw_text_clipped(c, x, y, txt, size, ink, left, top, right, bottom,
        (flags & 1) != 0, (flags & 2) != 0,face);
    let width = min(advance, right - x);
    let thickness = max(1, (size + 8) / 16);
    if (flags & 4) != 0 {
        let underline = y + size + max(1, size / 7);
        raster::fill_rect(c, x, max(top, underline), width,
            min(bottom, underline + thickness) - max(top, underline), ink);
    }
    if (flags & 8) != 0 {
        let strike = y + size * 7 / 10;
        raster::fill_rect(c, x, max(top, strike), width,
            min(bottom, strike + thickness) - max(top, strike), ink);
    }
    return advance;
}

// Formatting spans are non-overlapping and sorted by paragraph and byte offset.
// Style a grapheme according to its first scalar, including combining marks.
fn draw_document_line(c: raster::Canvas&, doc: const writer::WriterDocument&, line: DocumentLine, txt: const u8[:],
                      size: i64, ink: raster::Rgba, left: i64, y: i64, top: i64, right: i64, bottom: i64) {
    var lo = 0;
    var hi = doc.spans.len;
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        let s = doc.spans[mid];
        if s.paragraph < line.paragraph || (s.paragraph == line.paragraph && s.first + s.count <= line.first) {
            lo = mid + 1;
        } else { hi = mid; }
    }
    if lo == doc.spans.len || doc.spans[lo].paragraph != line.paragraph || doc.spans[lo].first >= line.first + line.count {
        raster::draw_text_clipped(c, left, y, txt, size, ink, left, top, right, bottom);
        return;
    }
    var stops: i64[>..] = [];
    grapheme::offsets(txt, stops);
    var begin = 0;
    var flags = 0;
    var face = -1;
    var x = left;
    for stop in stops {
        let offset = line.first + stop;
        var style = 0;
        var next_face = -1;
        while lo < doc.spans.len && doc.spans[lo].paragraph == line.paragraph {
            let span = doc.spans[lo];
            if span.first > offset { break; }
            if offset < span.first + span.count { style = span.flags; next_face = word_fonts::face(span.family[..]); break; }
            lo++;
        }
        if style == flags && face == next_face && stop < txt.len { continue; }
        if stop > begin {
            x += draw_document_run(c, txt[begin..stop], flags, face, size, ink, x, y, left, top, right, bottom);
        }
        flags = style;
        face = next_face;
        begin = stop;
    }
}

fn word_heading_target(doc: const writer::WriterDocument&, paragraph: i64, forward: bool) -> i64 {
    var row = clamp(paragraph,0,doc.blocks.len);
    while row > 0 || forward {
        row += if forward { 1 } else { -1 };
        if row <= 0 || row > doc.blocks.len { break; }
        if doc.blocks[row-1].kind == writer::BLK_HEADING { return row; }
    }
    return 0;
}

fn word_heading_scroll(c: const raster::Canvas&, spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&, row: i64) -> i64 {
    var result = layout::LayoutResult { .. };
    var lines: DocumentLine[>..] = [];
    if !document_text_layout(c,spec,doc,lines,result) { return -1; }
    let g = document_geometry(spec,doc,max(1,result.pages.len));
    for pl in result.placements {
        if lines[pl.block_id].paragraph == row {
            let top,_,_ = document_line(g,pl,doc.section.margin_top,doc.blocks[row-1],true);
            var target = spec;
            target.scroll_y = top+g.scroll-g.top-16;
            return document_geometry(target,doc,max(1,result.pages.len)).scroll;
        }
    }
    return -1;
}

fn word_tool_flags(spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&) -> bool[14] {
    var flags: bool[14] = [true;14];
    flags[0] = false;
    flags[WORD_PARAGRAPH] = spec.proofing_enabled && spec.caret_paragraph > 0 && spec.caret_paragraph <= doc.blocks.len;
    flags[WORD_LANGUAGE] = flags[WORD_PARAGRAPH] && spec.anchor_byte != spec.caret_byte;
    flags[WORD_COMMENT] = doc.blocks.len > 0;
    if spec.ribbon_tab == WORD_REFERENCES {
        flags[WORD_PREVIOUS] = word_heading_target(doc,spec.caret_paragraph,false) > 0;
        flags[WORD_NEXT] = word_heading_target(doc,spec.caret_paragraph,true) > 0;
    }
    flags[WORD_ZOOM_OUT] = spec.zoom_pct >= 35;
    flags[WORD_ZOOM_IN] = spec.zoom_pct <= 390;
    return flags;
}

fn word_fit_zoom(spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&, whole: bool) -> i64 {
    let g = document_geometry(spec,doc,1);
    let width = max(0,g.canvas_w-24)*100/max(1,doc.section.width_px);
    let height = max(0,g.bottom-g.top-2*g.gap)*100/max(1,doc.section.height_px);
    return clamp(if whole { min(width,height) } else { width },25,400);
}

fn word_status_space(zoom_minus: i64, button_x: i64, inline_button: bool) -> i64
    requires targets: zoom_minus >= 168 && (!inline_button || (button_x >= 131 && button_x <= zoom_minus-8))
    ensures readable: result >= 111
    ensures zoom_clear: result+12 <= zoom_minus-16
    ensures language_clear: !inline_button || result+12 == button_x-8
    ensures uses_space: inline_button || result+12 == zoom_minus-16
{
    if inline_button { return button_x-20; }
    return zoom_minus-28;
}

// Never render a truncated word count as a smaller number. Retain page
// position and the unsaved marker before spending space on the word count.
fn word_status_text(c: const raster::Canvas&, space: i64, en: bool, dirty: bool,
                    page: i64, pages: i64, words: i64, out: u8[>..]&) {
    out.clear();
    if en { out.append(str("Page ",page," of ",pages,"     Words: ",words)); }
    else { out.append(str("第 ",page," 页，共 ",pages," 页    字数：",words)); }
    if dirty { out.append(if en { "     Unsaved changes" } else { "     未保存" }); }
    if raster::measure_canvas_text(c,out[..],12) <= space { return; }
    out.clear();
    if dirty { out.append("* "); }
    out.append(str(page,"/",pages));
    let end = out.len;
    if en { out.append(str("    Words: ",words)); }
    else { out.append(str(" 页    字数：",words)); }
    if raster::measure_canvas_text(c,out[..],12) > space { out.resize(end,0); }
}

fn render_document_surface(c: raster::Canvas&, spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let backdrop = if pal.dark { raster::hex(0x393B42) } else { raster::hex(0xE5E5E7) };
    if !raster::init(c, spec.width, spec.height, backdrop) { return false; }
    var layout_result = layout::LayoutResult { .. };
    var lines: DocumentLine[>..] = [];
    if !document_text_layout(c, spec, doc, lines, layout_result) { return false; }
    let pages = max(1, layout_result.pages.len);
    let g = document_geometry(spec, doc, pages);
    let pane_w = g.pane_w;
    let canvas_w = g.canvas_w;
    let ruler_h = g.ruler_h;
    let z = g.zoom;
    let pw = g.pw;
    let ph = g.ph;
    let px = g.px;
    let first = g.first;
    let wy = g.top;
    let right = g.right;
    var pi = first;
    while pi < pages {
        let py = document_page_y(g, pi);
        if py >= lo.status_bar.y { break; }
        // Page shadow scales with the page, independently of the canvas DPR.
        raster::box_shadow_clipped(c,px,py,pw,ph,0,(8*z+50)/100,(28*z+50)/100,
            raster::rgba(30,38,55,26),0,wy,canvas_w,lo.status_bar.y);
        raster::fill_rect(c, px, py, pw, ph, pal.page_sheet);
        raster::stroke_rect(c, px, py, pw, ph, 1, pal.line);
        pi++;
    }
    for pl in layout_result.placements {
        if pl.page_index < first { continue; }
        if pl.page_index >= pi { break; }
        let line = lines[pl.block_id];
        let b = doc.blocks[line.paragraph - 1];
        let py = document_page_y(g, pl.page_index);
        let by, bh, size = document_line(g,pl,doc.section.margin_top,b,line.first == 0);
        if by >= lo.status_bar.y { break; }
        if by + bh <= wy { continue; }
        let off = b.text_off + line.first;
        let txt = doc.text_pool[off..off + line.count];
        let table = b.kind == writer::BLK_TABLE;
        if table { raster::stroke_rect(c, g.left, by, right - g.left, bh, 1, pal.line_strong); }
        let top = max(wy, by);
        let bottom = min(by + bh, py + ph);
        let edit_bottom = min(bottom, g.bottom);
        var cursor_x = -1;
        if spec.caret_paragraph == line.paragraph && !table && g.left < g.content_right && top < edit_bottom {
            let cursor = clamp(spec.caret_byte, 0, b.text_len);
            let anchor, caret = document_selection(c,txt,size,spec.anchor_byte-line.first,cursor-line.first,doc.spans[..],line);
            let a = min(g.left + anchor, g.content_right);
            let bpos = min(g.left + caret, g.content_right);
            if a != bpos {
                raster::fill_rect(c, min(a, bpos), top, abs(a - bpos), edit_bottom - top, raster::rgba(40, 100, 232, 65));
            }
            let end = line.first + line.count;
            let owns_stop = cursor >= line.first && (cursor < end || (cursor == end && !line.soft_wrap));
            if owns_stop && g.left + caret <= g.content_right { cursor_x = min(g.content_right - 1, g.left + caret); }
        }
        if table {
            raster::draw_text_clipped(c, g.left + 6, by, txt, size, pal.page_ink, g.left, top, right, bottom);
        } else {
            draw_document_line(c, doc, line, txt, size, pal.page_ink, g.left, by, top, right, bottom);
        }
        if cursor_x >= 0 { raster::fill_rect(c, cursor_x, top, 1, edit_bottom - top, pal.blue); }
    }
    if ruler_h > 0 {
        raster::fill_rect(c, 0, lo.workspace.y, canvas_w, ruler_h, pal.panel_soft);
        for tick in pw / 10 { raster::fill_rect(c, px + tick * 10, wy - 8, 1, if tick % 5 == 0 { 8 } else { 4 }, pal.muted); }
    }
    if pane_w > 0 {
        raster::fill_rect(c, canvas_w, lo.workspace.y, pane_w, lo.workspace.h, pal.panel);
        raster::draw_text(c, canvas_w + 14, lo.workspace.y + 12, if spec.english { "Review" } else { "审阅" }, 13, pal.ink);
    }
    let heading = if spec.caret_paragraph > 0 && spec.caret_paragraph <= doc.blocks.len {
        doc.blocks[spec.caret_paragraph-1].heading_level
    } else { 0 };
    draw_office_ribbon(c, spec.width, kgpui_theme::SURFACE_DOCUMENT, spec.theme_mode, spec.ribbon_collapsed, spec.english,[true; 8],heading,spec.ribbon_scroll,spec.ribbon_tab,spec.ribbon_first);
    if !spec.ribbon_collapsed && spec.ribbon_tab != WORD_HOME {
        draw_word_tools(c,spec.width,spec.english,spec.ribbon_tab,pal,word_tool_flags(spec,doc),spec.show_ruler,spec.show_review_pane);
    }
    let sy = lo.status_bar.y;
    raster::fill_rect(c, 0, sy, spec.width, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, sy, spec.width, 1, pal.line);
    var status: u8[>..] = [];
    let selected = word_proofing::has_selection(spec.caret_paragraph,spec.caret_byte,spec.anchor_byte);
    let compact_zoom = spec.width <= 420;
    let zoom_minus,_,_,_ = zoom_geometry(spec.width,compact_zoom);
    let show_language = spec.proofing_enabled && selected;
    let bx,by = word_proofing::button(spec.width,spec.height);
    let status_right = if spec.width >= 320 { 12+word_status_space(zoom_minus,bx,show_language && !compact_zoom) } else { zoom_minus-16 };
    word_status_text(c,status_right-12,spec.english,spec.dirty,first+1,pages,document_word_count(doc),status);
    raster::draw_text_clipped(c,12,sy+(if compact_zoom { 2 } else { 6 }),status[..],12,pal.muted,
        12,sy,status_right,if compact_zoom && show_language { by } else { spec.height });
    if show_language {
        raster::fill_rounded_rect(c,bx,by,98,20,4,pal.panel_strong);
        if spec.proofing_focus == word_proofing::STATUS_BUTTON { raster::stroke_rect(c,bx,by,98,20,1,pal.blue); }
        if spec.proofing_focus == word_proofing::REVIEW_BUTTON && spec.ribbon_tab == WORD_REVIEW && !spec.ribbon_collapsed {
            let span = word_tool_width(clamp(spec.width,320,4096));
            raster::stroke_rect(c,8+2*span,42,span-4,62,1,pal.blue);
        }
        raster::draw_text(c,bx+7,by+3,if spec.english { "Language…" } else { "校对语言…" }, 11,pal.blue);
    }
    draw_status_zoom(c, spec.width, sy, z, pal, pal.blue, compact_zoom);
    return true;
}
