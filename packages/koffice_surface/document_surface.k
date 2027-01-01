namespace koffice_surface;
import std;
import koffice_raster;
import koffice_layout;
import kgpui;
import koffice_docx;
import koffice_grapheme;
import .office_ribbon;
import .scrollbar;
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
    eye_care: bool = false,
    show_outline: bool = false,
    show_revisions: bool = true,
    table_focus_id: i64 = -1,
    table_focus_row: i64 = -1,
    table_focus_col: i64 = -1,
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

fn count_slice_words(s: const u8[:]) -> i64 {
    var words = 0;
    var in_word = false;
    each_utf8(s) { cp =>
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
    return words;
}

fn document_word_count(doc: const writer::WriterDocument&) -> i64 {
    var words = 0;
    for b in doc.blocks {
        words += count_slice_words(doc.text_pool[b.text_off..b.text_off + b.text_len]);
    }
    for cell in doc.table_cells {
        words += count_slice_words(doc.text_pool[cell.text_off..cell.text_off + cell.text_len]);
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

fn document_block_font_size(g: DocumentGeometry, b: writer::DocBlock) -> i64 {
    if b.font_size_px > 0 { return clamp((b.font_size_px * g.zoom + 50) / 100, 6, 96); }
    return document_font_size(g, b.kind, b.heading_level);
}

fn document_line_indent_px(g: DocumentGeometry, b: writer::DocBlock, first: bool) -> i64 {
    let left_px = (b.left_indent_px * g.zoom + 50) / 100;
    if b.list_prefix.len > 0 {
        return clamp(left_px, 0, max(0, g.right - g.left - 32));
    }
    let extra = if first { (b.first_line_px * g.zoom + 50) / 100 } else { 0 };
    return clamp(left_px + extra, 0, max(0, g.right - g.left - 32));
}

fn document_line(g: DocumentGeometry, pl: layout::Placement, mt: i64, b: writer::DocBlock, first: bool) -> i64, i64, i64 {
    // Margins participate in pagination but do not extend the caret or hit area.
    let before = if first { b.space_before_px } else { 0 };
    let top = document_page_y(g, pl.page_index) + (mt + (pl.y as i64) + before) * g.zoom / 100;
    let height = max(1, b.height_px * g.zoom / 100);
    return top, height, document_block_font_size(g, b);
}

// Byte intervals are relative to the paragraph, excluding explicit line separators.
// At a soft break the shared caret stop belongs to the start of the following line.
struct DocumentLine {
    block_idx: i64 = 0,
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

// WPS/GB-T CJK Kinsoku Shori (中文标点避头尾规则):
// Characters forbidden at the start of a wrapped line (避头标点).
fn is_kinsoku_no_start(g: const u8[:]) -> bool {
    if g.len == 1 {
        let c = g[0];
        return c == ',' || c == '.' || c == ';' || c == ':' || c == '?' || c == '!' ||
               c == ')' || c == ']' || c == '}';
    }
    return g == "，" || g == "。" || g == "、" || g == "；" || g == "：" ||
           g == "？" || g == "！" || g == "”" || g == "’" || g == "）" ||
           g == "】" || g == "》" || g == "〉" || g == "」" || g == "』" ||
           g == "…" || g == "—";
}

// Characters forbidden at the end of a wrapped line (避尾标点).
fn is_kinsoku_no_end(g: const u8[:]) -> bool {
    if g.len == 1 {
        let c = g[0];
        return c == '(' || c == '[' || c == '{';
    }
    return g == "“" || g == "‘" || g == "（" || g == "【" || g == "《" ||
           g == "〈" || g == "「" || g == "『";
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
            // Wrap at the previous valid word/Kinsoku boundary, falling back to a single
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
        let cur_g = text[a..b];
        i++;
        if (ch == ' ' || ch == '\t' || ch == '-' || ch >= 0xe3) && !is_kinsoku_no_end(cur_g) {
            let next_ok = if i + 1 < stops.len { !is_kinsoku_no_start(text[stops[i]..stops[i + 1]]) } else { true };
            if next_ok { best = i; }
        }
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
        if b.kind == writer::BLK_TABLE || b.kind == writer::BLK_IMAGE {
            let p_id = if b.para_index > 0 { b.para_index } else { i + 1 };
            lines.push(DocumentLine { block_idx: i, paragraph: p_id, first: 0, count: b.text_len, .. });
        } else {
            let text = doc.text_pool[b.text_off..b.text_off + b.text_len];
            let indent = document_line_indent_px(g, b, true);
            let avail = max(1, width - indent);
            let p_id = if b.para_index > 0 { b.para_index } else { i + 1 };
            if !wrap_styled(c,text,p_id,avail,document_block_font_size(g,b),lines,doc.spans[..]) { return false; }
            for li in first..lines.len { lines[li].block_idx = i; }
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
        let b = doc.blocks[line.block_idx];
        let top, height, size = document_line(g,pl,doc.section.margin_top,b,line.first == 0);
        if top > y { break; }
        if y >= top + height || y >= document_page_y(g, pl.page_index) + g.ph { continue; }
        if b.kind != writer::BLK_PARA && b.kind != writer::BLK_HEADING { return 0, 0; }
        let off = b.text_off + line.first;
        let txt = doc.text_pool[off..off + line.count];
        var stops: i64[>..] = [];
        grapheme::offsets(txt, stops);
        var pen = g.left + document_line_indent_px(g, b, line.first == 0);
        if b.align == 1 || b.align == 2 {
            let tw = raster::measure_canvas_text(c, txt, size);
            let slack = max(0, (g.right - pen) - tw);
            pen += if b.align == 1 { slack / 2 } else { slack };
        }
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

// Render OMML / Writer math block (stacked fractions `num/den` and AA vector `sqrt(...)`).
fn draw_math_block(c: raster::Canvas&, txt: const u8[:], size: i64, ink: raster::Rgba,
                   left: i64, y: i64, top: i64, right: i64, bottom: i64) {
    if txt.len == 0 || right <= left + 8 { return; }
    let slash = find(txt, "/");
    if slash > 0 && slash + 1 < txt.len {
        let num = trim(txt[..slash]);
        let den = trim(txt[slash + 1..]);
        let sub_sz = max(8, (size * 78 + 50) / 100);
        let nw = raster::measure_canvas_text(c, num, sub_sz);
        let dw = raster::measure_canvas_text(c, den, sub_sz);
        let bar_w = max(12, max(nw, dw) + 8);
        let cx = left + max(0, (right - left) / 2);
        let bar_y = y + sub_sz + 3;
        raster::draw_text_clipped(c, cx - nw / 2, y, num, sub_sz, ink, left, top, right, bottom, false, true);
        if bar_y >= top && bar_y < bottom {
            raster::fill_rect(c, cx - bar_w / 2, bar_y, bar_w, 1, ink);
        }
        raster::draw_text_clipped(c, cx - dw / 2, bar_y + 3, den, sub_sz, ink, left, top, right, bottom, false, true);
        return;
    }
    if starts_with(txt, "sqrt(") && txt.len > 6 && txt[txt.len - 1] == ')' {
        let inner = txt[5..txt.len - 1];
        let iw = raster::measure_canvas_text(c, inner, size);
        let total_w = iw + 16;
        let sx = left + max(0, (right - left - total_w) / 2);
        let sy = y + 2;
        if sy >= top && sy + size < bottom {
            var rad = raster::Path2D { .. };
            raster::path_move_to(rad, (sx as f64), (sy + size * 6 / 10) as f64);
            raster::path_line_to(rad, (sx + 4) as f64, (sy + size) as f64);
            raster::path_line_to(rad, (sx + 10) as f64, sy as f64);
            raster::path_line_to(rad, (sx + total_w) as f64, sy as f64);
            raster::stroke_path_styled(c, rad, 1.3, ink, raster::CAP_ROUND, raster::JOIN_ROUND, 0.0, 0.0);
        }
        raster::draw_text_clipped(c, sx + 13, sy + 2, inner, size, ink, left, top, right, bottom, false, true);
        return;
    }
    let mw = raster::measure_canvas_text(c, txt, size);
    let mx = left + max(0, (right - left - mw) / 2);
    raster::draw_text_clipped(c, mx, y, txt, size, ink, left, top, right, bottom, false, true);
}

fn draw_document_run(c: raster::Canvas&, txt: const u8[:], flags: i64, face: i64, size: i64, ink: raster::Rgba,
                     highlight_set: bool, highlight_rgb: u32,
                     x: i64, y: i64, left: i64, top: i64, right: i64, bottom: i64,
                     double_underline: bool = false, vert_align: i64 = 0, wavy_underline: bool = false,
                     caps_mode: i64 = 0) -> i64 {
    var upper_buf: u8[>..] = [];
    if caps_mode > 0 {
        for ch in txt {
            upper_buf.push(if ch >= 'a' && ch <= 'z' { (ch - 32) as u8 } else { ch });
        }
    }
    let render_txt = if caps_mode > 0 { upper_buf[..] } else { txt };
    let base_sz = if caps_mode == 2 { max(6, (size * 82 + 50) / 100) } else { size };
    let eff_size = if vert_align == 1 || vert_align == 2 { max(6, (base_sz * 68 + 50) / 100) } else { base_sz };
    let eff_y = if vert_align == 1 { y - max(1, size / 6) }
                else if vert_align == 2 { y + size - eff_size + max(1, size / 6) }
                else if caps_mode == 2 { y + size - eff_size }
                else { y };
    if highlight_set {
        let adv_est = raster::measure_canvas_text(c, render_txt, eff_size, face);
        let hx0 = max(left, x);
        let hx1 = min(right, x + adv_est);
        let hy0 = max(top, y);
        let hy1 = min(bottom, y + size + 3);
        if hx1 > hx0 && hy1 > hy0 {
            raster::fill_rect(c, hx0, hy0, hx1 - hx0, hy1 - hy0, raster::hex(highlight_rgb));
        }
    }
    let advance = raster::draw_text_clipped(c, x, eff_y, render_txt, eff_size, ink, left, top, right, bottom,
        (flags & 1) != 0, (flags & 2) != 0,face);
    let width = min(advance, right - x);
    let thickness = max(1, (eff_size + 8) / 16);
    if (flags & 4) != 0 {
        let underline = eff_y + eff_size + max(1, eff_size / 7);
        if wavy_underline && underline >= top + 1 && underline + 1 < bottom {
            raster::draw_wavy_underline(c, x, underline, width, ink);
        } else {
            raster::fill_rect(c, x, max(top, underline), width,
                min(bottom, underline + thickness) - max(top, underline), ink);
            if double_underline {
                let u2 = underline + max(2, thickness + 1);
                if u2 < bottom {
                    raster::fill_rect(c, x, max(top, u2), width,
                        min(bottom, u2 + thickness) - max(top, u2), ink);
                }
            }
        }
    }
    if (flags & 8) != 0 {
        let strike = eff_y + eff_size * 7 / 10;
        raster::fill_rect(c, x, max(top, strike), width,
            min(bottom, strike + thickness) - max(top, strike), ink);
    }
    return advance;
}

// Formatting spans are non-overlapping and sorted by paragraph and byte offset.
// Style a grapheme according to its first scalar, including combining marks.
fn draw_document_line(c: raster::Canvas&, doc: const writer::WriterDocument&, line: DocumentLine, txt: const u8[:],
                      size: i64, ink: raster::Rgba, base_bold: bool, dark: bool,
                      left: i64, y: i64, top: i64, right: i64, bottom: i64, justify: bool = false,
                      base_italic: bool = false, zoom: i64 = 100,
                      tab_stop_px: i64 = 0, tab_align: i64 = 0, tab_leader: i64 = 0) {
    let base_flags = (if base_bold { 1 } else { 0 }) | (if base_italic { 2 } else { 0 });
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
        // WPS-style TOC right-aligned tab with dot leaders ("1. Overview ...... 12")
        var tab_idx = -1;
        for ti in txt.len { if txt[ti] == '\t' { tab_idx = ti; break; } }
        if tab_idx > 0 && tab_idx + 1 < txt.len && right > left + 60 {
            let lhs = txt[..tab_idx];
            let rhs = txt[tab_idx + 1..];
            let lw = raster::draw_text_clipped(c, left, y, lhs, size, ink, left, top, right, bottom, base_bold, base_italic);
            let rw = raster::measure_canvas_text(c, rhs, size);
            let stop_x = if tab_stop_px > 0 { min(right, left + (tab_stop_px * zoom + 50) / 100) } else { right };
            let rx = if tab_align == 1 { max(left + lw + 8, stop_x - rw / 2) }
                     else if tab_align == 3 { max(left + lw + 8, stop_x) }
                     else { max(left + lw + 12, stop_x - rw) };
            raster::draw_text_clipped(c, rx, y, rhs, size, ink, left, top, right, bottom, base_bold, base_italic);
            let eff_leader = if tab_stop_px > 0 || tab_align > 0 { tab_leader } else { 1 };
            let dy = y + size - max(2, size / 5);
            if eff_leader == 1 && dy >= top && dy < bottom {
                var dx = left + lw + 6;
                while dx + 4 < rx - 4 {
                    raster::fill_rect(c, dx, dy, 1, 1, ink);
                    dx += 5;
                }
            } else if eff_leader == 2 && dy >= top && dy < bottom && rx - 4 > left + lw + 6 {
                raster::fill_rect(c, left + lw + 6, dy, (rx - 4) - (left + lw + 6), 1, ink);
            }
            return;
        }
        if justify && line.soft_wrap && right > left + 24 {
            let line_w = raster::measure_canvas_text(c, txt, size);
            let slack = (right - left) - line_w;
            if slack > 1 && slack <= (right - left) / 3 {
                var jstops: i64[>..] = [];
                grapheme::offsets(txt, jstops);
                let gaps = jstops.len - 2;
                if gaps >= 2 {
                    var jx = left;
                    for gi in gaps + 1 {
                        let seg = txt[jstops[gi]..jstops[gi + 1]];
                        let adv = raster::draw_text_clipped(c, jx, y, seg, size, ink, left, top, right, bottom, base_bold, base_italic);
                        jx += adv;
                        if gi < gaps {
                            jx += (slack * (gi + 1)) / gaps - (slack * gi) / gaps;
                        }
                    }
                    return;
                }
            }
        }
        raster::draw_text_clipped(c, left, y, txt, size, ink, left, top, right, bottom, base_bold, base_italic);
        return;
    }
    var stops: i64[>..] = [];
    grapheme::offsets(txt, stops);
    var begin = 0;
    var flags = base_flags;
    var face = -1;
    var run_ink = ink;
    var hl_set = false;
    var hl_rgb: u32 = 0xFFF066;
    var dbl_u = false;
    var wavy_u = false;
    var v_align = 0;
    var run_sz = 0;
    var run_caps = 0;
    var x = left;
    for stop in stops {
        let offset = line.first + stop;
        var style = base_flags;
        var next_face = -1;
        var next_ink = ink;
        var next_hl_set = false;
        var next_hl_rgb: u32 = 0xFFF066;
        var next_dbl_u = false;
        var next_wavy_u = false;
        var next_v_align = 0;
        var next_sz = 0;
        var next_caps = 0;
        while lo < doc.spans.len && doc.spans[lo].paragraph == line.paragraph {
            let span = doc.spans[lo];
            if span.first > offset { break; }
            if offset < span.first + span.count {
                style = span.flags | base_flags;
                next_face = word_fonts::face(span.family[..]);
                if span.rgb_set && !(dark && span.rgb == 0) { next_ink = raster::hex(span.rgb); }
                else if span.is_link {
                    next_ink = if dark { raster::hex(0x60A5FA) } else { raster::hex(0x2563EB) };
                    style = style | 4;
                }
                next_hl_set = span.highlight_set;
                next_hl_rgb = span.highlight_rgb;
                next_dbl_u = span.double_underline;
                next_wavy_u = span.wavy_underline;
                next_v_align = span.vert_align;
                next_sz = span.size_px;
                next_caps = span.caps_mode;
                break;
            }
            lo++;
        }
        let same_ink = (next_ink.r == run_ink.r && next_ink.g == run_ink.g && next_ink.b == run_ink.b);
        if style == flags && face == next_face && same_ink && next_hl_set == hl_set && next_hl_rgb == hl_rgb &&
            next_dbl_u == dbl_u && next_wavy_u == wavy_u && next_v_align == v_align && next_sz == run_sz && next_caps == run_caps && stop < txt.len { continue; }
        if stop > begin {
            var seg = txt[begin..stop];
            // ECMA-376 §17.3.3.31 visual parity: trim single unpreserved boundary space between CJK styled runs.
            if stop < txt.len && seg.len >= 2 && seg[seg.len - 1] == ' ' && seg[seg.len - 2] >= 0x80 && txt[stop] >= 0x80 {
                seg = seg[..seg.len - 1];
            }
            if begin > 0 && seg.len >= 2 && seg[0] == ' ' && txt[begin - 1] >= 0x80 && seg[1] >= 0x80 {
                seg = seg[1..];
            }
            if seg.len > 0 {
                let eff_sz = if run_sz > 0 { max(6, (run_sz * zoom + 50) / 100) } else { size };
                let eff_ry = if run_sz > 0 { y + size - eff_sz } else { y };
                x += draw_document_run(c, seg, flags, face, eff_sz, run_ink, hl_set, hl_rgb, x, eff_ry, left, top, right, bottom, dbl_u, v_align, wavy_u, run_caps);
            }
        }
        flags = style;
        face = next_face;
        run_ink = next_ink;
        hl_set = next_hl_set;
        hl_rgb = next_hl_rgb;
        dbl_u = next_dbl_u;
        wavy_u = next_wavy_u;
        v_align = next_v_align;
        run_sz = next_sz;
        run_caps = next_caps;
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

fn word_tool_flags(spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&) -> bool[21] {
    var flags: bool[21] = [true;21];
    flags[WORD_ACCEPT] = spec.proofing_enabled && doc.pending_revision >= 0;
    flags[WORD_REJECT] = flags[WORD_ACCEPT];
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

fn document_total_height(c: const raster::Canvas&, spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&) -> i64 {
    var layout_result = layout::LayoutResult { .. };
    var lines: DocumentLine[>..] = [];
    if !document_text_layout(c, spec, doc, lines, layout_result) { return max(1, doc.section.height_px); }
    let pages = max(1, layout_result.pages.len);
    let g = document_geometry(spec, doc, pages);
    return max(1, pages * (g.ph + g.gap) + g.ruler_h + g.gap);
}

fn document_outline_hit(spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&, x: i64, y: i64) -> i64 {
    if !spec.show_outline || spec.width < 900 || x < 0 || x >= 204 { return -1; }
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let top = lo.workspace.y + 34;
    if y < top || y >= lo.status_bar.y { return -1; }
    var oy = top;
    for b, bi in doc.blocks {
        if b.kind != writer::BLK_HEADING || b.heading_level < 1 { continue; }
        if oy + 24 > lo.status_bar.y { break; }
        if y >= oy && y < oy + 24 { return if b.para_index > 0 { b.para_index } else { bi + 1 }; }
        oy += 26;
    }
    return -1;
}

// Expand {PAGE} and {NUMPAGES} dynamic fields in DOCX headers and footers.
fn expand_page_fields(tmpl: const u8[:], page_num: i64, total_pages: i64, out: u8[>..]&) {
    out.clear();
    var i = 0;
    while i < tmpl.len {
        if i + 6 <= tmpl.len && tmpl[i..i + 6] == "{PAGE}" {
            out.append(str(page_num));
            i += 6;
        } else if i + 10 <= tmpl.len && tmpl[i..i + 10] == "{NUMPAGES}" {
            out.append(str(total_pages));
            i += 10;
        } else {
            out.push(tmpl[i]);
            i++;
        }
    }
}

fn render_document_surface(c: raster::Canvas&, spec: DocumentSurfaceSpec, doc: const writer::WriterDocument&) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let backdrop = if pal.dark { raster::hex(0x393B42) }
                   else if spec.eye_care { raster::hex(0xD8E8DC) }
                   else { raster::hex(0xE5E5E7) };
    let sheet_bg = if !pal.dark && spec.eye_care { raster::hex(0xC7EDCC) }
                   else if !pal.dark && doc.section.page_color_rgb != 0xFFFFFF { raster::hex(doc.section.page_color_rgb) }
                   else { pal.page_sheet };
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
        raster::fill_rect(c, px, py, pw, ph, sheet_bg);
        let mt_px = (doc.section.margin_top * z + 50) / 100;
        let mb_px = (doc.section.margin_bottom * z + 50) / 100;
        // WPS-style subtle page margin L-shaped crop marks at the 4 corners of printable area.
        let crop_c = if pal.dark { raster::hex(0x4B5563) } else { raster::hex(0xCBD5E1) };
        let ml_x = g.left;
        let mr_x = right;
        let mt_y = py + mt_px;
        let mb_y = py + ph - mb_px;
        if mt_y > wy + 8 && mt_y < lo.status_bar.y {
            raster::fill_rect(c, max(px + 4, ml_x - 10), mt_y, 10, 1, crop_c);
            raster::fill_rect(c, ml_x, max(py + 4, mt_y - 10), 1, 10, crop_c);
            raster::fill_rect(c, mr_x, mt_y, min(10, px + pw - mr_x - 4), 1, crop_c);
            raster::fill_rect(c, mr_x, max(py + 4, mt_y - 10), 1, 10, crop_c);
        }
        if mb_y > wy && mb_y < lo.status_bar.y - 8 {
            raster::fill_rect(c, max(px + 4, ml_x - 10), mb_y, 10, 1, crop_c);
            raster::fill_rect(c, ml_x, mb_y, 1, min(10, py + ph - mb_y - 4), crop_c);
            raster::fill_rect(c, mr_x, mb_y, min(10, px + pw - mr_x - 4), 1, crop_c);
            raster::fill_rect(c, mr_x, mb_y, 1, min(10, py + ph - mb_y - 4), crop_c);
        }
        raster::stroke_rect(c, px, py, pw, ph, 1, pal.line);
        if doc.section.page_border && pw > 40 && ph > 40 {
            let bcol = if pal.dark { raster::hex(0x64748B) } else { raster::hex(0x475569) };
            raster::stroke_double_rect(c, px + 14, py + 14, pw - 28, ph - 28, 3, bcol);
        }
        // Subtle centered translucent page watermark (WPS enterprise CONFIDENTIAL / 内部资料 parity)
        if doc.section.watermark.len > 0 && pw > 120 && ph > 120 {
            let wm_sz = clamp((44 * z + 50) / 100, 16, 84);
            let wm_w = raster::measure_canvas_text(c, doc.section.watermark[..], wm_sz);
            let wm_x = px + max(16, (pw - wm_w) / 2);
            let wm_y = py + (ph - wm_sz) / 2;
            let wm_c = if pal.dark { raster::rgba(148, 163, 184, 42) } else { raster::rgba(148, 163, 184, 58) };
            let clip_y0 = max(wy, py + 16);
            let clip_y1 = min(lo.status_bar.y, py + ph - 16);
            if clip_y1 > clip_y0 {
                raster::draw_text_clipped(c, wm_x, wm_y, doc.section.watermark[..], wm_sz, wm_c,
                    px + 16, clip_y0, px + pw - 16, clip_y1, true, false);
            }
        }
        // Multi-column vertical separator rules when enabled in section layout
        if doc.section.columns > 1 && doc.section.col_separator && mb_y > mt_y {
            let body_w = max(1, right - g.left);
            let cols = clamp(doc.section.columns, 2, 6);
            let sep_y0 = max(wy, mt_y);
            let sep_y1 = min(lo.status_bar.y, mb_y);
            if sep_y1 > sep_y0 {
                for ci in 1..cols {
                    let sx = g.left + (body_w * ci) / cols;
                    raster::fill_rect(c, sx, sep_y0, 1, sep_y1 - sep_y0, crop_c);
                }
            }
        }
        // Render page header & footer in margin bands (honoring different_first_page & {PAGE}/{NUMPAGES})
        let hf_sz = clamp((11 * z + 50) / 100, 7, 24);
        let hdr_raw = if pi == 0 && doc.section.different_first_page { doc.section.header_first[..] } else { doc.section.header_default[..] };
        let ftr_raw = if pi == 0 && doc.section.different_first_page { doc.section.footer_first[..] } else { doc.section.footer_default[..] };
        let disp_page = max(1, doc.section.page_num_start) + pi;
        var hdr_buf: u8[>..] = [];
        var ftr_buf: u8[>..] = [];
        if hdr_raw.len > 0 && mt_px >= 20 {
            expand_page_fields(hdr_raw, disp_page, pages, hdr_buf);
            let hdr_txt = hdr_buf[..];
            let hy = py + max(8, mt_px / 2 - hf_sz / 2);
            let hw = raster::measure_canvas_text(c, hdr_txt, hf_sz);
            let hx = max(g.left, right - hw);
            if hy >= wy && hy + hf_sz < lo.status_bar.y {
                raster::draw_text_clipped(c, hx, hy, hdr_txt, hf_sz, pal.muted,
                    g.left, max(wy, py), right, min(lo.status_bar.y, py + mt_px));
                if hy + hf_sz + 4 < py + mt_px {
                    raster::fill_rect(c, g.left, hy + hf_sz + 3, max(0, right - g.left), 1, pal.line);
                }
            }
        }
        if ftr_raw.len > 0 && mb_px >= 20 {
            expand_page_fields(ftr_raw, disp_page, pages, ftr_buf);
            let ftr_txt = ftr_buf[..];
            let fy = py + ph - max(16, mb_px / 2 + hf_sz / 2);
            let fw = raster::measure_canvas_text(c, ftr_txt, hf_sz);
            let fx = g.left + max(0, (right - g.left - fw) / 2);
            if fy >= wy && fy + hf_sz < lo.status_bar.y {
                if fy - 4 > py + ph - mb_px {
                    raster::fill_rect(c, g.left, fy - 4, max(0, right - g.left), 1, pal.line);
                }
                raster::draw_text_clipped(c, fx, fy, ftr_txt, hf_sz, pal.muted,
                    g.left, max(wy, py + ph - mb_px), right, min(lo.status_bar.y, py + ph));
            }
        }
        // WPS-style footnote separator rule & footnotes above bottom margin on page 0
        if pi == 0 && doc.notes.len > 0 && mb_y > wy + 40 {
            var fn_cnt = 0;
            for n in doc.notes { if !n.is_endnote { fn_cnt++; } }
            if fn_cnt > 0 {
                let show_n = min(fn_cnt, 3);
                let fn_sz = clamp((10 * z + 50) / 100, 7, 18);
                let fn_h = fn_sz + 4;
                let rule_y = mb_y - show_n * fn_h - 8;
                if rule_y > wy && rule_y < lo.status_bar.y {
                    raster::fill_rect(c, g.left, rule_y, max(40, (right - g.left) / 3), 1, pal.muted);
                    var fi = 0;
                    for n in doc.notes {
                        if n.is_endnote || fi >= show_n { continue; }
                        let ny = rule_y + 4 + fi * fn_h;
                        if ny + fn_sz < lo.status_bar.y {
                            let fline = str(n.id, ". ", n.text[..]);
                            raster::draw_text_clipped(c, g.left, ny, fline[..], fn_sz, pal.muted,
                                g.left, max(wy, rule_y), right, min(lo.status_bar.y, mb_y));
                        }
                        fi++;
                    }
                }
            }
        }
        pi++;
    }
    for pl in layout_result.placements {
        if pl.page_index < first { continue; }
        if pl.page_index >= pi { break; }
        let line = lines[pl.block_id];
        let b = doc.blocks[line.block_idx];
        let py = document_page_y(g, pl.page_index);
        let by, bh, size = document_line(g,pl,doc.section.margin_top,b,line.first == 0);
        if by >= lo.status_bar.y { break; }
        if by + bh <= wy { continue; }
        let off = b.text_off + line.first;
        let txt = doc.text_pool[off..off + line.count];
        let table = b.kind == writer::BLK_TABLE;
        let image = b.kind == writer::BLK_IMAGE;
        let top = max(wy, by);
        let bottom = min(by + bh, py + ph);
        let edit_bottom = min(bottom, g.bottom);
        let indent_px = document_line_indent_px(g, b, line.first == 0);
        var line_left = g.left + indent_px;
        if !table && !image && (b.align == 1 || b.align == 2) {
            let tw = raster::measure_canvas_text(c, txt, size);
            let slack = max(0, (right - line_left) - tw);
            line_left += if b.align == 1 { slack / 2 } else { slack };
        }
        var cursor_x = -1;
        if spec.caret_paragraph == line.paragraph && !table && !image && line_left < g.content_right && top < edit_bottom {
            let cursor = clamp(spec.caret_byte, 0, b.text_len);
            let anchor, caret = document_selection(c,txt,size,spec.anchor_byte-line.first,cursor-line.first,doc.spans[..],line);
            let a = min(line_left + anchor, g.content_right);
            let bpos = min(line_left + caret, g.content_right);
            if a != bpos {
                raster::fill_rect(c, min(a, bpos), top, abs(a - bpos), edit_bottom - top, raster::rgba(40, 100, 232, 65));
            }
            let end = line.first + line.count;
            let owns_stop = cursor >= line.first && (cursor < end || (cursor == end && !line.soft_wrap));
            if owns_stop && line_left + caret <= g.content_right { cursor_x = min(g.content_right - 1, line_left + caret); }
        }
        let paper_dark = ((sheet_bg.r as i64) * 299 + (sheet_bg.g as i64) * 587 + (sheet_bg.b as i64) * 114) / 1000 < 128;
        let block_ink = if b.rgb_set {
            if paper_dark { raster::hex(0x6CB4EE) } else { raster::hex(b.rgb) }
        } else { pal.page_ink };
        if image && b.image_id >= 0 && b.image_id < doc.images.len {
            let img = doc.images[b.image_id];
            let raw = doc.media_pool[img.raw_off..img.raw_off + img.raw_len];
            var decoded = raster::Image { .. };
            let ok_img = raster::decode_png(raw, decoded) || raster::decode_bmp(raw, decoded) || raster::decode_jpeg(raw, decoded);
            let iw = min(right - g.left, max(16, (img.width_px * z + 50) / 100));
            let ih = max(16, (img.height_px * z + 50) / 100);
            var ix = g.left;
            if b.align == 1 { ix = g.left + max(0, (right - g.left - iw) / 2); }
            else if b.align == 2 { ix = max(g.left, right - iw); }
            if ok_img {
                if img.floating {
                    raster::box_shadow_clipped(c, ix, by, iw, ih, 0, 3, 10, raster::rgba(15, 23, 42, 22), g.left - 8, top, right + 8, bottom);
                }
                let _ = raster::blit_image_scaled(c, decoded, ix, by, iw, ih);
                if img.floating {
                    raster::stroke_rect(c, ix, by, iw, ih, 1, pal.line);
                }
            } else {
                raster::fill_rect(c, ix, max(top, by), iw, max(0, min(bottom, by + ih) - max(top, by)), pal.panel_soft);
                raster::stroke_rect(c, ix, by, iw, ih, 1, pal.line_strong);
            }
        } else if b.kind == writer::BLK_MATH {
            draw_math_block(c, txt, size, block_ink, g.left, by, top, right, bottom);
        } else if table && b.table_id >= 0 && b.table_id < doc.tables.len {
            let meta = doc.tables[b.table_id];
            let full_tw = max(1, right - g.left);
            let tw = max(min(full_tw, 48), (full_tw * clamp(meta.width_pct, 20, 100)) / 100);
            let t_left = g.left + (if meta.tbl_align == 1 { (full_tw - tw) / 2 } else if meta.tbl_align == 2 { full_tw - tw } else { 0 });
            let t_right = t_left + tw;
            let rows_n = max(1, meta.rows);
            let cols_n = max(1, meta.cols);
            let row_h = max(20, bh / rows_n);
            var row_y: i64[33] = [0; 33];
            let use_rh = meta.row_height_sum > 0 && rows_n <= 32;
            var rh_acc = 0;
            for ri_y in min(rows_n, 32) + 1 {
                if ri_y == rows_n { row_y[ri_y] = by + bh; }
                else if use_rh {
                    row_y[ri_y] = by + (bh * rh_acc) / meta.row_height_sum;
                    rh_acc += if meta.row_heights[ri_y] > 0 { meta.row_heights[ri_y] } else { 32 };
                } else {
                    row_y[ri_y] = by + ri_y * row_h;
                }
            }
            let cw = max(1, tw / cols_n);
            var col_x: i64[17] = [0; 17];
            let use_weights = meta.col_weight_sum > 0 && cols_n <= 16;
            var w_acc = 0;
            for ci in min(cols_n, 16) + 1 {
                if ci == cols_n { col_x[ci] = t_right; }
                else if use_weights {
                    col_x[ci] = t_left + (tw * w_acc) / meta.col_weight_sum;
                    let cw_i = if meta.col_weights[ci] > 0 { meta.col_weights[ci] } else { max(1, meta.col_weight_sum / cols_n) };
                    w_acc += cw_i;
                } else {
                    col_x[ci] = t_left + ci * cw;
                }
            }
            let bdr_clr = raster::hex(meta.border_rgb);
            let out_clr = raster::hex(meta.outer_rgb);
            let cell_sz = clamp((13 * z + 50) / 100, 7, 36);
            for cell in doc.table_cells {
                if cell.table_id != b.table_id || cell.v_merge_cont { continue; }
                let ry = if cell.row < 32 { row_y[cell.row] } else { by + cell.row * row_h };
                let span_r = min(rows_n, cell.row + max(1, cell.row_span));
                let rh = if span_r == rows_n { max(row_h, by + bh - ry) }
                         else if span_r <= 32 { max(18, row_y[span_r] - ry) }
                         else { (span_r - cell.row) * row_h };
                let cx = if cell.col < 16 { col_x[cell.col] } else { t_left + cell.col * cw };
                let span_end = min(cols_n, cell.col + max(1, cell.col_span));
                let cell_w = if span_end == cols_n { max(1, t_right - cx) }
                             else if span_end <= 16 { max(1, col_x[span_end] - cx) }
                             else { (span_end - cell.col) * cw };
                let cy0 = max(top, ry);
                let cy1 = min(bottom, ry + rh);
                if cy1 <= cy0 { continue; }
                if cell.fill_set {
                    let raw_c = raster::hex(cell.fill_rgb);
                    let eff_c = if spec.eye_care && !pal.dark && raw_c.r > 215 && raw_c.g > 215 && raw_c.b > 215 {
                        raster::hex(0xB8E3BF)
                    } else { raw_c };
                    raster::fill_rect(c, cx, cy0, cell_w, cy1 - cy0, eff_c);
                } else if meta.banded_rows && cell.row > 0 && (cell.row % 2) == 0 {
                    let zbg = if paper_dark { raster::hex(0x1E242B) } else { raster::hex(0xF8FAFC) };
                    raster::fill_rect(c, cx, cy0, cell_w, cy1 - cy0, zbg);
                }
                let cbdr = if cell.border_rgb_set { raster::hex(cell.border_rgb) } else { bdr_clr };
                if !meta.hide_inside_v && cell.border_mask == 15 && !cell.bottom_double && !cell.bottom_thick {
                    raster::stroke_rect(c, cx, ry, cell_w, rh, 1, cbdr);
                } else {
                    if (cell.border_mask & 1) != 0 { raster::fill_rect(c, cx, ry, cell_w, 1, cbdr); }
                    if (cell.border_mask & 4) != 0 {
                        let bth = if cell.bottom_thick { 2 } else { 1 };
                        raster::fill_rect(c, cx, ry + rh - bth, cell_w, bth, cbdr);
                        if cell.bottom_double && rh > 6 {
                            raster::fill_rect(c, cx, ry + rh - bth - 2, cell_w, 1, cbdr);
                        }
                    }
                    if !meta.hide_inside_v && (cell.border_mask & 8) != 0 { raster::fill_rect(c, cx, ry, 1, rh, cbdr); }
                    if !meta.hide_inside_v && (cell.border_mask & 2) != 0 { raster::fill_rect(c, cx + cell_w - 1, ry, 1, rh, cbdr); }
                }
                let ctxt = doc.text_pool[cell.text_off..cell.text_off + cell.text_len];
                var cink = if cell.text_set { raster::hex(cell.text_rgb) } else { pal.page_ink };
                if !cell.text_set && cell.fill_set {
                    let fc = raster::hex(cell.fill_rgb);
                    let fluma = ((fc.r as i64) * 299 + (fc.g as i64) * 587 + (fc.b as i64) * 114) / 1000;
                    if fluma < 105 { cink = raster::rgb(255, 255, 255); }
                }
                let cpad_x = max(2, (meta.cell_pad_x * z + 50) / 100);
                let cpad_y = max(1, (meta.cell_pad_y * z + 50) / 100);
                var tx_c = cx + cpad_x;
                let tw_c = raster::measure_canvas_text(c, ctxt, cell_sz);
                let avail_c = max(0, cell_w - cpad_x * 2);
                let ty_c = if cell.v_align == 0 { ry + cpad_y }
                           else if cell.v_align == 2 { ry + max(2, rh - cell_sz - cpad_y) }
                           else { ry + max(2, (rh - cell_sz) / 2 - 1) };
                if tw_c > avail_c && avail_c >= cell_sz * 2 && rh >= cell_sz * 2 + 6 {
                    var cstops: i64[>..] = [];
                    grapheme::offsets(ctxt, cstops);
                    var split_at = 0;
                    for stp in cstops {
                        if stp > 0 && raster::measure_canvas_text(c, ctxt[..stp], cell_sz) <= avail_c { split_at = stp; }
                    }
                    if split_at > 0 && split_at < ctxt.len {
                        let line_h_c = cell_sz + 3;
                        let ty0_c = if cell.v_align == 0 { ry + cpad_y }
                                    else if cell.v_align == 2 { ry + max(2, rh - line_h_c * 2 - cpad_y) }
                                    else { ry + max(2, (rh - line_h_c * 2) / 2) };
                        raster::draw_text_clipped(c, cx + cpad_x, ty0_c, ctxt[..split_at],
                            cell_sz, cink, cx + 3, cy0, cx + cell_w - 3, cy1, cell.bold, cell.italic);
                        raster::draw_text_clipped(c, cx + cpad_x, ty0_c + line_h_c, ctxt[split_at..],
                            cell_sz, cink, cx + 3, cy0, cx + cell_w - 3, cy1, cell.bold, cell.italic);
                    } else {
                        raster::draw_text_clipped(c, tx_c, ty_c, ctxt,
                            cell_sz, cink, cx + 3, cy0, cx + cell_w - 3, cy1, cell.bold, cell.italic);
                    }
                } else {
                    if cell.align == 1 || cell.align == 2 {
                        tx_c = cx + cpad_x + (if cell.align == 1 { max(0, (avail_c - tw_c) / 2) } else { max(0, avail_c - tw_c) });
                    }
                    raster::draw_text_clipped(c, tx_c, ty_c, ctxt,
                        cell_sz, cink, cx + 3, cy0, cx + cell_w - 3, cy1, cell.bold, cell.italic);
                    if cell.underline && tw_c > 0 && ty_c + cell_sz + 1 < cy1 {
                        raster::fill_rect(c, tx_c, ty_c + cell_sz + 1, min(tw_c, max(0, cx + cell_w - 3 - tx_c)), 1, cink);
                    }
                }
                if spec.table_focus_id == b.table_id && spec.table_focus_row == cell.row && spec.table_focus_col == cell.col {
                    raster::stroke_rect(c, cx + 1, cy0 + 1, max(1, cell_w - 2), max(1, cy1 - cy0 - 2), 2, pal.blue);
                    let caret_x = min(cx + cell_w - 4, cx + 8 + raster::measure_canvas_text(c, ctxt, cell_sz));
                    let caret_y = max(cy0 + 2, ty_c);
                    raster::fill_rect(c, caret_x, caret_y, 1, min(cell_sz + 2, max(1, cy1 - caret_y - 2)), pal.blue);
                }
            }
            // Crisp top, header-divider & bottom outer table borders
            raster::fill_rect(c, t_left, by, tw, 2, out_clr);
            let hdr_div_y = if use_rh && rows_n >= 2 { row_y[1] } else { by + row_h };
            if rows_n >= 2 && hdr_div_y < bottom {
                raster::fill_rect(c, t_left, hdr_div_y, tw, 1, out_clr);
            }
            raster::fill_rect(c, t_left, by + bh - 1, tw, 2, out_clr);
        } else if table {
            let tw = right - g.left;
            // Render structured tab/newline delimited tables as real grid cells.
            var row_count = 1;
            for ch in txt { if ch == '\n' { row_count++; } }
            let row_h = max(18, bh / row_count);
            var r_idx = 0;
            var r_start = 0;
            for pos in txt.len + 1 {
                if pos < txt.len && txt[pos] != '\n' { continue; }
                let row_txt = txt[r_start..pos];
                let ry = by + r_idx * row_h;
                let rh = if r_idx + 1 == row_count { by + bh - ry } else { row_h };
                if r_idx == 0 && row_count > 1 {
                    raster::fill_rect(c, g.left, max(top, ry), tw, max(0, min(bottom, ry + rh) - max(top, ry)), pal.panel_soft);
                }
                var cols = 1;
                for ch in row_txt { if ch == '\t' { cols++; } }
                let cw = max(1, tw / cols);
                var c_idx = 0;
                var c_start = 0;
                for cp in row_txt.len + 1 {
                    if cp < row_txt.len && row_txt[cp] != '\t' { continue; }
                    let cx = g.left + c_idx * cw;
                    let cell_w = if c_idx + 1 == cols { right - cx } else { cw };
                    raster::stroke_rect(c, cx, ry, cell_w, rh, 1, pal.line_strong);
                    raster::draw_text_clipped(c, cx + 6, ry + max(2, (rh - size) / 2), row_txt[c_start..cp],
                        size, pal.page_ink, cx + 2, max(top, ry), cx + cell_w - 2, min(bottom, ry + rh));
                    c_idx++;
                    c_start = cp + 1;
                }
                r_idx++;
                r_start = pos + 1;
            }
        } else {
            // WPS/Word paragraph background shading (<w:shd>) & left/right borders (<w:pBdr><w:left|right>)
            if b.shading_set || b.border_left_set || b.border_right_set {
                let sy0 = max(top, by - 2);
                let sy1 = min(bottom, by + bh + 2);
                if sy1 > sy0 {
                    if b.shading_set && right > g.left + 8 {
                        raster::fill_rect(c, g.left - 4, sy0, (right - g.left) + 8, sy1 - sy0, raster::hex(b.shading_rgb));
                    }
                    if b.border_left_set {
                        raster::fill_rect(c, max(px + 8, g.left - 6), sy0, 3, sy1 - sy0, raster::hex(b.border_left_rgb));
                    }
                    if b.border_right_set {
                        raster::fill_rect(c, min(px + pw - 8, right + 2), sy0, 1, sy1 - sy0, raster::hex(b.border_right_rgb));
                    }
                }
            }
            // Paragraph top border (<w:pBdr><w:top>)
            if b.border_top_set && line.first == 0 && right > g.left + 8 {
                let bty = by - 2;
                if bty >= top && bty < bottom {
                    let btc = raster::hex(b.border_top_rgb);
                    if b.border_top_dashed {
                        var dx = g.left;
                        while dx < right {
                            raster::fill_rect(c, dx, bty, min(6, right - dx), 1, btc);
                            dx += 10;
                        }
                    } else {
                        raster::fill_rect(c, g.left, bty, right - g.left, 1, btc);
                    }
                }
            }
            // Paragraph bottom border (<w:pBdr><w:bottom>, e.g. GB/T 9704 red-header divider or resume rule)
            if b.border_bottom_set && line.first + line.count >= b.text_len && right > g.left + 8 {
                let bby = by + bh + 1;
                if bby >= top && bby + 3 < bottom {
                    let bbc = raster::hex(b.border_bottom_rgb);
                    let red_hdr = b.border_bottom_rgb == 0xFF0000 || b.border_bottom_rgb == 0xCC0000 || b.border_bottom_rgb == 0xC00000;
                    let b_thick = max(b.border_bottom_px, if red_hdr { 2 } else { 1 });
                    if b.border_bottom_dashed {
                        var dx = g.left;
                        while dx < right {
                            raster::fill_rect(c, dx, bby, min(6, right - dx), b_thick, bbc);
                            dx += 10;
                        }
                    } else {
                        raster::fill_rect(c, g.left, bby, right - g.left, b_thick, bbc);
                        if b.border_bottom_double {
                            raster::fill_rect(c, g.left, bby + b_thick + 2, right - g.left, 1, bbc);
                        }
                    }
                }
            }
            if line.first == 0 && b.list_prefix.len > 0 {
                let marker_off = max(0, ((b.left_indent_px + min(0, b.first_line_px)) * g.zoom + 50) / 100);
                let mx = g.left + marker_off;
                let my = by + size / 2 + 1;
                if b.list_prefix[..] == "*" {
                    let dot = max(4, (5 * g.zoom + 50) / 100);
                    raster::fill_rounded_rect(c, mx + 3, my - dot / 2, dot, dot, dot / 2, block_ink);
                } else if b.list_prefix[..] == "o" {
                    let dot = max(5, (6 * g.zoom + 50) / 100);
                    raster::draw_ring(c, mx + 3, my - dot / 2, dot, block_ink);
                } else if b.list_prefix[..] == "s" {
                    let dot = max(4, (5 * g.zoom + 50) / 100);
                    raster::fill_rect(c, mx + 3, my - dot / 2, dot, dot, block_ink);
                } else {
                    raster::draw_text_clipped(c, mx, by, b.list_prefix[..], size, block_ink, g.left, top, line_left, bottom);
                }
            }
            if line.first == 0 && (txt == "---" || txt == "___" || txt == "***") && right > g.left + 16 {
                let hr_y = by + max(4, bh / 2);
                if hr_y >= top && hr_y < bottom {
                    raster::fill_rect(c, g.left, hr_y, right - g.left, 1, pal.line_strong);
                }
            } else {
                draw_document_line(c, doc, line, txt, size, block_ink, b.bold, pal.dark, line_left, by, top, right, bottom, b.align == 3, b.italic, g.zoom, b.tab_stop_px, b.tab_align, b.tab_leader);
            }
            if doc.section.line_num_mode != writer::LINE_NUM_NONE && g.left - px >= 28 {
                let lsz = clamp((10 * z + 50) / 100, 7, 16);
                let lnum = str(pl.block_id + 1);
                let lw = raster::measure_canvas_text(c, lnum[..], lsz);
                raster::draw_text_clipped(c, max(px + 4, g.left - 14 - lw), by + max(0, (size - lsz) / 2),
                    lnum[..], lsz, pal.muted, px + 2, top, g.left - 8, bottom);
            }
            if spec.show_revisions && doc.revisions.len > 0 {
                for rev in doc.revisions {
                    if rev.status == writer::REV_PENDING && rev.text.len > 0 && find(txt, rev.text[..]) >= 0 {
                        let rcol = if rev.kind == writer::REV_DELETE { pal.red } else { pal.blue };
                        raster::fill_rect(c, max(px + 4, g.left - 10), top, 2, max(1, edit_bottom - top), rcol);
                        if rev.kind == writer::REV_DELETE {
                            raster::fill_rect(c, line_left, by + size * 6 / 10, min(right - line_left, raster::measure_canvas_text(c, txt, size)), 1, pal.red);
                        }
                        break;
                    }
                }
            }
        }
        if cursor_x >= 0 { raster::fill_rect(c, cursor_x, top, 1, edit_bottom - top, pal.blue); }
    }
    if ruler_h > 0 {
        raster::fill_rect(c, 0, lo.workspace.y, canvas_w, ruler_h, pal.panel_soft);
        raster::fill_rect(c, px, lo.workspace.y + 3, pw, ruler_h - 6, pal.line);
        raster::fill_rect(c, g.left, lo.workspace.y + 3, max(0, right - g.left), ruler_h - 6, pal.panel);
        let cm_px = max(24, (38 * z + 50) / 100);
        var cm = 0;
        while g.left + cm * cm_px < right {
            let tx = g.left + cm * cm_px;
            raster::fill_rect(c, tx, wy - 9, 1, 7, pal.muted);
            if cm > 0 && cm <= 20 {
                let lbl = str(cm);
                raster::draw_text(c, tx - 3, lo.workspace.y + 4, lbl[..], 9, pal.muted);
            }
            if tx + cm_px / 2 < right { raster::fill_rect(c, tx + cm_px / 2, wy - 6, 1, 4, pal.muted); }
            if tx + cm_px / 4 < right { raster::fill_rect(c, tx + cm_px / 4, wy - 4, 1, 2, pal.muted); }
            if tx + (cm_px * 3) / 4 < right { raster::fill_rect(c, tx + (cm_px * 3) / 4, wy - 4, 1, 2, pal.muted); }
            cm++;
        }
        // Smooth anti-aliased WPS-style left & right margin indent handles
        var lm = raster::Path2D { .. };
        let lfx = g.left as f64;
        let rtop = (lo.workspace.y + 4) as f64;
        raster::path_move_to(lm, lfx - 4.5, rtop);
        raster::path_line_to(lm, lfx + 4.5, rtop);
        raster::path_line_to(lm, lfx + 4.5, rtop + 3.5);
        raster::path_line_to(lm, lfx, rtop + 7.5);
        raster::path_line_to(lm, lfx - 4.5, rtop + 3.5);
        raster::path_close(lm);
        raster::fill_path(c, lm, pal.blue, raster::FILL_NONZERO);
        var rm = raster::Path2D { .. };
        let rfx = right as f64;
        let rbot = (wy - 3) as f64;
        raster::path_move_to(rm, rfx, rbot - 6.5);
        raster::path_line_to(rm, rfx + 4.5, rbot - 2.0);
        raster::path_line_to(rm, rfx + 4.5, rbot);
        raster::path_line_to(rm, rfx - 4.5, rbot);
        raster::path_line_to(rm, rfx - 4.5, rbot - 2.0);
        raster::path_close(rm);
        raster::fill_path(c, rm, pal.blue, raster::FILL_NONZERO);
        raster::fill_rect(c, 0, wy - 1, canvas_w, 1, pal.line);
    }
    if spec.show_outline && spec.width >= 900 {
        let ow = 204;
        raster::fill_rect(c, 0, lo.workspace.y, ow, lo.workspace.h, pal.panel);
        raster::fill_rect(c, ow - 1, lo.workspace.y, 1, lo.workspace.h, pal.line);
        raster::draw_text(c, 12, lo.workspace.y + 10, if spec.english { "Navigation" } else { "目录导航" }, 12, pal.muted);
        raster::button_text(c, ow - 32, lo.workspace.y, 30, 32, "×", 13, pal.muted);
        raster::fill_rect(c, 10, lo.workspace.y + 28, ow - 20, 1, pal.line);
        var oy = lo.workspace.y + 34;
        var active_hd = -1;
        var first_hd = -1;
        for b, bi in doc.blocks {
            if b.kind != writer::BLK_HEADING || b.heading_level < 1 { continue; }
            let pnum = if b.para_index > 0 { b.para_index } else { bi + 1 };
            if first_hd < 0 { first_hd = pnum; }
            if spec.caret_paragraph >= pnum { active_hd = pnum; }
        }
        if active_hd < 0 { active_hd = first_hd; }
        let pill_bg = if pal.dark { pal.panel_strong } else { raster::hex(0xE8F0FE) };
        for b, bi in doc.blocks {
            if b.kind != writer::BLK_HEADING || b.heading_level < 1 { continue; }
            if oy + 24 > lo.status_bar.y { break; }
            let pnum = if b.para_index > 0 { b.para_index } else { bi + 1 };
            let act = pnum == active_hd;
            if act {
                raster::fill_rounded_rect(c, 6, oy, ow - 14, 22, 4, pill_bg);
                raster::fill_rect(c, 6, oy + 4, 3, 14, pal.blue);
            }
            let indent = (clamp(b.heading_level, 1, 3) - 1) * 12;
            let txt = doc.text_pool[b.text_off..b.text_off + b.text_len];
            raster::draw_text_clipped(c, 14 + indent, oy + 4, txt, 11,
                if act { pal.blue } else { pal.ink }, 10, oy, ow - 10, oy + 22);
            oy += 26;
        }
    }
    let total_doc_h = pages * (ph + g.gap) + ruler_h + g.gap;
    draw_v_scrollbar(c, canvas_w - 11, wy + 2, max(0, lo.status_bar.y - wy - 4), lo.workspace.h, total_doc_h, g.scroll, pal);
    if pane_w > 0 {
        raster::fill_rect(c, canvas_w, lo.workspace.y, pane_w, lo.workspace.h, pal.panel);
        raster::fill_rect(c, canvas_w, lo.workspace.y, 1, lo.workspace.h, pal.line);
        raster::draw_text(c, canvas_w + 14, lo.workspace.y + 12, if spec.english { "Review" } else { "审阅" }, 13, pal.ink);
        raster::fill_rect(c, canvas_w + 12, lo.workspace.y + 34, pane_w - 24, 1, pal.line);
        var card_y = lo.workspace.y + 44;
        for rev in doc.revisions {
            if card_y + 58 > lo.status_bar.y { break; }
            let accent_c = if rev.kind == writer::REV_DELETE { pal.red } else { pal.blue };
            raster::fill_rounded_rect(c, canvas_w + 12, card_y, pane_w - 24, 52, 6, pal.panel_soft);
            raster::stroke_rounded_rect(c, canvas_w + 12, card_y, pane_w - 24, 52, 6, 1, pal.line);
            raster::fill_rounded_rect(c, canvas_w + 12, card_y + 6, 3, 40, 1, accent_c);
            let kind_lbl = if rev.kind == writer::REV_DELETE { if spec.english { "Deleted" } else { "删除修订" } }
                           else { if spec.english { "Inserted" } else { "插入修订" } };
            raster::draw_text_clipped(c, canvas_w + 22, card_y + 8, kind_lbl, 11, accent_c,
                canvas_w + 20, card_y + 4, canvas_w + pane_w - 16, card_y + 24, true, false);
            raster::draw_text_clipped(c, canvas_w + 22, card_y + 26, rev.text[..], 12, pal.ink,
                canvas_w + 20, card_y + 24, canvas_w + pane_w - 16, card_y + 48);
            card_y += 62;
        }
    }
    var heading = 0;
    if spec.caret_paragraph > 0 {
        var found_blk = -1;
        for b, bi in doc.blocks {
            if b.para_index == spec.caret_paragraph { found_blk = bi; break; }
        }
        if found_blk < 0 && spec.caret_paragraph <= doc.blocks.len && doc.blocks[spec.caret_paragraph - 1].para_index == 0 {
            found_blk = spec.caret_paragraph - 1;
        }
        if found_blk >= 0 { heading = doc.blocks[found_blk].heading_level; }
    }
    draw_office_ribbon(c, spec.width, kgpui_theme::SURFACE_DOCUMENT, spec.theme_mode, spec.ribbon_collapsed, spec.english,[true; 8],heading,spec.ribbon_scroll,spec.ribbon_tab,spec.ribbon_first);
    if !spec.ribbon_collapsed && spec.ribbon_tab != WORD_HOME {
        draw_word_tools(c,spec.width,spec.english,spec.ribbon_tab,pal,word_tool_flags(spec,doc),spec.show_ruler,spec.show_review_pane);
        if spec.ribbon_tab == WORD_REVIEW && spec.width >= 720 && doc.pending_revision >= 0 {
            let x = 680;
            let kind = if doc.pending_deletion { if spec.english { "Delete" } else { "删除" } }
                       else { if spec.english { "Insert" } else { "插入" } };
            let title = str(kind," #",doc.pending_revision);
            raster::draw_text_clipped(c,x,51,title[..],12,pal.blue,x,43,spec.width-8,73);
            raster::draw_text_clipped(c,x,79,doc.revision_preview[..],12,pal.ink,x,74,spec.width-8,103);
        }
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
        if spec.proofing_focus == word_proofing::STATUS_BUTTON { raster::stroke_rounded_rect(c,bx,by,98,20,4,1,pal.blue); }
        if spec.proofing_focus == word_proofing::REVIEW_BUTTON && spec.ribbon_tab == WORD_REVIEW && !spec.ribbon_collapsed {
            let span = word_tool_width(clamp(spec.width,320,4096));
            raster::stroke_rounded_rect(c,8+2*span,42,span-4,62,6,1,pal.blue);
        }
        raster::button_text(c,bx,by,98,20,if spec.english { "Language…" } else { "校对语言…" }, 11,pal.blue);
    }
    draw_status_zoom(c, spec.width, sy, z, pal, pal.blue, compact_zoom);
    return true;
}
