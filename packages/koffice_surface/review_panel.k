// DOCX review pane. All coordinates are logical and confined to the document workspace.
namespace koffice_surface;
import std;
import text.unicode;
import koffice_grapheme;
import koffice_raster;
import koffice_docx;
import kgpui;
import .office_ribbon;

fn review_panel_width(width: i64) -> i64 {
    return clamp(width, 0, 312);
}

fn review_close_hit(x: i64, y: i64, width: i64, height: i64, collapsed: bool) -> bool {
    let lo = office_layout(width, height, collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let top = lo.workspace.y;
    return width >= 40 && lo.workspace.h >= 37 &&
        x >= width - 36 && x < width - 8 && y >= top + 9 && y < top + 37;
}

fn review_counts(doc: const writer::WriterDocument&) -> i64, i64 {
    var pending = 0;
    var total = 0;
    for item in doc.comments {
        if item.deleted { continue; }
        total++;
        if !item.resolved { pending++; }
    }
    return pending, total;
}

// Break only between UTF-8 scalars, preferring whitespace for Latin words.
fn review_break(s: const u8[:], width: i64, size: i64) -> i64 {
    var i = 0;
    var span = 0;
    var sep = 0;
    while i < s.len {
        let start = i;
        let b = s[i];
        i++;
        if b == '\n' { return i; }
        while i < s.len && (s[i] & 192) == 128 { i++; }
        // Use logical cell widths for both measurement and pointer hit testing.
        // Pointer events have no access to the workspace's font-backed canvas.
        let wide = b >= 128 || b == 'm' || b == 'w' || b == 'W' || b == 'M';
        let cap = b >= 'A' && b <= 'Z';
        span += if wide { size } else if cap { (size * 8 + 9) / 10 }
            else if b == ' ' { (size * 4 + 9) / 10 } else { (size * 6 + 9) / 10 };
        if span > width {
            if sep > 0 { return sep; }
            return if start > 0 { start } else { i };
        }
        if b == ' ' || b == '\t' { sep = i; }
    }
    return i;
}

fn review_wrap(c: raster::Canvas&, s: const u8[:], x: i64, y: i64, right: i64, bottom: i64,
               size: i64, step: i64, ink: raster::Rgba, paint: bool) -> i64 {
    var pos = 0;
    var row = y;
    while pos < s.len && row < bottom && x < right {
        let end = pos + review_break(s[pos..], right - x, size);
        var stop = end;
        while stop > pos && (s[stop - 1] == '\n' || s[stop - 1] == '\r') { stop--; }
        if paint { raster::draw_text_clipped(c, x, row, s[pos..stop], size, ink, x, y, right, bottom); }
        row += step;
        pos = end;
    }
    return row;
}

fn review_paragraph(path: const u8[:]) -> i64 {
    let prefix = "/body/p[";
    if path.len < prefix.len + 2 || path[..prefix.len] != prefix || path[path.len - 1] != ']' { return -1; }
    var n = 0;
    for digit in path[prefix.len..path.len - 1] {
        if digit < '0' || digit > '9' || n > 10000000 { return -1; }
        n = n * 10 + digit - '0';
    }
    return n - 1;
}

fn review_card(c: raster::Canvas&, doc: const writer::WriterDocument&, idx: i64, left: i64, top: i64,
               right: i64, bottom: i64, english: bool, pal: kgpui_theme::Palette, draw: bool, selected: bool) -> i64 {
    let item = doc.comments[idx];
    let margin = left + 11;
    let x = margin + 38;
    let end = right - 10;
    let author_tint = if pal.dark { raster::hex(0xff9c9c) } else { raster::hex(0xb84545) };
    let accent = if item.resolved { pal.line_strong } else { raster::hex(0xd65c5c) };
    let border = if selected { pal.blue } else if item.resolved { pal.line_strong } else if pal.dark { raster::hex(0x663d43) } else { raster::hex(0xe6bcbc) };
    let ink = if item.resolved { pal.body } else { pal.ink };
    var limit = bottom;
    // Measure with exactly the same line breaker used for painting, stopping at the clip edge.
    for pass in (if draw { 2 } else { 1 }) {
        let paint = pass == 1;
        if paint {
            let h = limit - top;
            let w = right - left;
            raster::fill_rounded_rect(c, left, top, w, h, 8, border);
            raster::fill_rounded_rect(c, left + 1, top + 1, w - 2, h - 2, 7, pal.panel);
            raster::fill_rect(c, left, top + 6, 2, h - 12, accent);
            let y = top + 10;
            if y + 30 <= limit {
                let fill = if pal.dark { raster::hex(0x2e2027) } else { raster::hex(0xfaebeb) };
                raster::fill_rounded_rect(c, margin, y, 30, 30, 7, fill);
                var n = min(1, item.author.len);
                while n < item.author.len && (item.author[n] & 192) == 128 { n++; }
                let initial = item.author[..n];
                let ix = margin + (30 - raster::measure_canvas_text(c, initial, 10)) / 2;
                raster::draw_text_clipped(c, ix, y + 7, initial, 10, author_tint, margin, y, margin + 30, y + 30);
            }
            let state = if item.resolved { if english { "Resolved" } else { "已解决" } }
                else { if english { "Open" } else { "待处理" } };
            let sx = end - raster::measure_canvas_text(c, state, 10);
            let color = if item.resolved { pal.green } else { pal.muted };
            raster::draw_text_clipped(c, sx, y, state, 10, color, x, y, end, limit);
            raster::draw_text_clipped(c, x, y, item.author[..], 10, author_tint, x, y, sx - 6, limit);
            let p = review_paragraph(item.anchor_path[..]);
            if p >= 0 && p < doc.blocks.len {
                let para = doc.blocks[p];
                let txt = doc.text_pool[para.text_off..para.text_off + para.text_len];
                raster::draw_text_clipped(c, x, y + 16, txt, 9, pal.muted, x, y, end, limit);
            } else {
                raster::draw_text_clipped(c, x, y + 16, item.anchor_path[..], 9, pal.muted, x, y, end, limit);
            }
        }
        var y = review_wrap(c, item.text[..], x, top + 48, end, bottom, 10, 16, ink, paint);
        for reply in doc.replies {
            if y + 5 >= bottom { break; }
            if reply.comment_id != item.id { continue; }
            y += 5;
            let ry = y;
            let start = ry + 22;
            y = review_wrap(c, reply.text[..], x + 9, start, end - 7, bottom, 9, 14, pal.body, false) + 6;
            if paint {
                let h = min(limit, y) - ry;
                raster::fill_rounded_rect(c, x, ry, end - x, h, 5, pal.panel_soft);
                raster::fill_rect(c, x, ry, 2, h, border);
                raster::draw_text_clipped(c, x + 9, ry + 5, reply.author[..], 9, ink, x, ry, end - 7, limit);
                review_wrap(c, reply.text[..], x + 9, start, end - 7, limit, 9, 14, pal.body, true);
            }
        }
        limit = min(bottom, y + 10);
    }
    return limit;
}

fn draw_review_panel(c: raster::Canvas&, doc: const writer::WriterDocument&, theme_mode: i64,
                     english: bool, collapsed: bool, members: const u8[:], st: const ReviewInput&, interactive: bool) {
    if c.dpr < 1 || c.width < 1 || c.height < 1 { return; }
    let w = c.width / c.dpr;
    let h = c.height / c.dpr;
    let lo = office_layout(w, h, collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let top = lo.workspace.y;
    let bottom = lo.status_bar.y;
    if top >= bottom { return; }
    let pw = review_panel_width(w);
    let left = w - pw;
    let pal = kgpui_theme::palette(theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    raster::fill_rect(c, left, top, pw, bottom - top, pal.panel_soft);
    raster::fill_rect(c, left, top, pw, min(46, bottom - top), pal.panel);
    raster::fill_rect(c, left, top, 1, bottom - top, pal.line_strong);
    if top + 46 <= bottom { raster::fill_rect(c, left, top + 45, pw, 1, pal.line); }
    let x = left + 12;
    let title = if english { "Comments" } else { "批注" };
    raster::draw_text_clipped(c, x, top + 6, title, 11, pal.ink, x, top, w - 42, bottom);
    let pending, total = review_counts(doc);
    var summary: u8[>..] = [];
    if total == 0 { summary.append(if english { "No comments" } else { "没有批注" }); }
    else if english { summary.append(str(pending, " open · ", total, " total")); }
    else { summary.append(str(pending, " 条待处理 · 共 ", total, " 条")); }
    raster::draw_text_clipped(c, x, top + 23, summary[..], 9, pal.muted, x, top, w - 42, bottom);
    if review_close_hit(w - 22, top + 23, w, h, collapsed) {
        raster::draw_line(c, w - 26, top + 19, w - 18, top + 27, pal.muted);
        raster::draw_line(c, w - 18, top + 19, w - 26, top + 27, pal.muted);
    }
    let bar = if interactive { review_bar_height(pw, bottom - top) } else { 0 };
    if bar > 0 { review_composer(c, doc, st, left, w, bottom, bar, english, pal); }
    review_threads(c, doc, members, st, left, w, top, bottom - bar, english, pal, true, -1, -1);
}

fn review_threads(c: raster::Canvas&, doc: const writer::WriterDocument&, members: const u8[:],
                  st: const ReviewInput&, left: i64, w: i64, top: i64, bottom: i64, english: bool,
                  pal: kgpui_theme::Palette, draw: bool, hit_x: i64, hit_y: i64) -> i64 {
    let x = left + 12;
    var y = top + 54;
    if members.len > 0 {
        let label = if english { "Reviewers" } else { "审阅成员" };
        if draw { raster::draw_text_clipped(c, x, y, label, 10, pal.muted, x, y, w - 12, bottom); }
        y = review_wrap(c, members, x, y + 16, w - 12, min(bottom, y + 50), 11, 17, pal.ink, draw) + 9;
    }
    if w - left < 160 { return -1; }
    var skip = st.first;
    for i in doc.comments.len {
        if y >= bottom { break; }
        if doc.comments[i].deleted { continue; }
        if skip > 0 { skip--; continue; }
        let id = doc.comments[i].id;
        let end = review_card(c, doc, i, left + 10, y, w - 10, bottom, english, pal, draw, id == st.active_id);
        if hit_x >= left + 10 && hit_x < w - 10 && hit_y >= y && hit_y < end { return id; }
        y = end + 10;
    }
    return -1;
}

fn render_review_panel(c: raster::Canvas&, doc: const writer::WriterDocument&, theme_mode: i64,
                       english: bool, collapsed: bool, members: const u8[:]) {
    let st = ReviewInput { .. };
    draw_review_panel(c, doc, theme_mode, english, collapsed, members, st, false);
}

fn render_review_panel_input(c: raster::Canvas&, doc: const writer::WriterDocument&, theme_mode: i64,
                             english: bool, collapsed: bool, members: const u8[:], st: const ReviewInput&) {
    draw_review_panel(c, doc, theme_mode, english, collapsed, members, st, true);
}

// These intents leave the document and its history to the workspace. The draft is
// retained across rejected edits, and cleared only after a confirmed submission.
const REVIEW_PASS: i64 = 0;
const REVIEW_HANDLED: i64 = 1;
const REVIEW_CLOSE: i64 = 2;
const REVIEW_ADD: i64 = 3;
const REVIEW_REPLY: i64 = 4;
const REVIEW_RESOLVE: i64 = 5;
const REVIEW_REOPEN: i64 = 6;

struct ReviewInput {
    active_id: i64 = -1,
    first: i64 = 0,
    focused: bool = false,
    composing: bool = false,
    invalid: bool = false,
    draft: u8[..256] = "",
    preedit: u8[..256] = "",
}

fn review_bar_height(width: i64, height: i64) -> i64 {
    if width < 160 || height < 84 { return 0; }
    return if height >= 140 { 84 } else { 38 };
}

fn review_selected(doc: const writer::WriterDocument&, id: i64) -> i64 {
    if id < 0 { return -1; }
    for i in doc.comments.len {
        if doc.comments[i].id == id && !doc.comments[i].deleted { return i; }
    }
    return -1;
}

fn review_card_at(doc: const writer::WriterDocument&, st: const ReviewInput&, x: i64, y: i64,
                  w: i64, h: i64, collapsed: bool, members: const u8[:]) -> i64 {
    let lo = office_layout(w, h, collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let left = w - review_panel_width(w);
    let bottom = lo.status_bar.y - review_bar_height(w - left, lo.workspace.h);
    if x < left + 10 || x >= w - 10 || y < lo.workspace.y + 54 || y >= bottom { return -1; }
    var measure = raster::Canvas { .. };
    let pal = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_DOCUMENT);
    return review_threads(measure, doc, members, st, left, w, lo.workspace.y, bottom, false, pal, false, x, y);
}

fn review_submitted(st: ReviewInput&) {
    st.draft.clear();
    st.preedit.clear();
    st.composing = false;
    st.invalid = false;
}

fn review_intent(st: const ReviewInput&, doc: const writer::WriterDocument&) -> i64 {
    if st.composing || st.invalid || trim(st.draft[..]).len == 0 { return REVIEW_HANDLED; }
    if st.active_id < 0 { return REVIEW_ADD; }
    if review_selected(doc, st.active_id) < 0 { return REVIEW_HANDLED; }
    return REVIEW_REPLY;
}

fn review_insert(st: ReviewInput&, text: const u8[:], preedit: bool) {
    st.preedit.clear();
    st.composing = preedit;
    st.invalid = !unicode::valid_utf8(text) || (!preedit && st.draft.len + text.len > 256);
    for ch in text { if ch < 32 && ch != 9 && ch != 10 && ch != 13 { st.invalid = true; } }
    if st.invalid { return; }
    if preedit { st.preedit.append(text); }
    else { st.draft.append(text); }
}

fn review_backspace(st: ReviewInput&) {
    st.invalid = false;
    let clusters, _, _ = grapheme::measure(st.draft[..]);
    var end = st.draft.len;
    while end > 0 {
        end--;
        while end > 0 && (st.draft[end] & 192) == 128 { end--; }
        let n, _, _ = grapheme::measure(st.draft[..end]);
        if n < clusters { break; }
    }
    while st.draft.len > end { st.draft.pop(); }
}

fn review_panel_event(st: ReviewInput&, doc: const writer::WriterDocument&, ev: const kgpui_input::UiEvent&,
                      w: i64, h: i64, collapsed: bool, members: const u8[:]) -> i64 {
    let lo = office_layout(w, h, collapsed, kgpui_theme::SURFACE_DOCUMENT);
    let left = w - review_panel_width(w);
    let bottom = lo.status_bar.y;
    let bar = review_bar_height(w - left, lo.workspace.h);
    let inside = ev.x >= left && ev.x < w && ev.y >= lo.workspace.y && ev.y < bottom;
    if ev.kind == kgpui_input::EVT_WHEEL && inside && ev.mods == 0 {
        let _, total = review_counts(doc);
        let delta = if ev.delta_y > 0 { -1 } else if ev.delta_y < 0 { 1 } else { 0 };
        st.first = clamp(st.first + delta, 0, max(0, total - 1));
        return REVIEW_HANDLED;
    }
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        if !inside {
            if st.composing { return REVIEW_HANDLED; }
            st.focused = false;
            return REVIEW_PASS;
        }
        if st.composing { return REVIEW_HANDLED; }
        if review_close_hit(ev.x, ev.y, w, h, collapsed) {
            st.focused = false;
            return REVIEW_CLOSE;
        }
        if ev.y >= bottom - bar {
            if bar == 38 || ev.y < bottom - 38 {
                if ev.x >= left + 10 && ev.x < w - 10 { st.focused = true; }
                return REVIEW_HANDLED;
            }
            if ev.y < bottom - 34 || ev.y >= bottom - 8 { return REVIEW_HANDLED; }
            let third = (w - left - 20) / 3;
            if ev.x >= left + 10 && ev.x < left + 10 + third - 4 {
                st.active_id = -1;
                st.focused = true;
            } else if ev.x >= left + 10 + third && ev.x < left + 10 + 2 * third - 4 {
                let idx = review_selected(doc, st.active_id);
                if idx >= 0 { return if doc.comments[idx].resolved { REVIEW_REOPEN } else { REVIEW_RESOLVE }; }
            } else if ev.x >= left + 10 + 2 * third && ev.x < w - 10 {
                return review_intent(st, doc);
            }
            return REVIEW_HANDLED;
        }
        let id = review_card_at(doc, st, ev.x, ev.y, w, h, collapsed, members);
        if id >= 0 {
            st.active_id = id;
            st.focused = true;
        }
        return REVIEW_HANDLED;
    }
    if !st.focused { return REVIEW_PASS; }
    if ev.kind == kgpui_input::EVT_IME_PREEDIT || ev.kind == kgpui_input::EVT_IME_COMMIT ||
       ev.kind == kgpui_input::EVT_TEXT_INPUT {
        review_insert(st, ev.text[..], ev.kind == kgpui_input::EVT_IME_PREEDIT);
        return REVIEW_HANDLED;
    }
    if ev.kind == kgpui_input::EVT_IME_CANCEL {
        review_insert(st, "", false);
        return REVIEW_HANDLED;
    }
    if ev.kind != kgpui_input::EVT_KEY_DOWN { return REVIEW_PASS; }
    if ev.key[..] == "Escape" {
        if st.composing { review_insert(st, "", false); }
        else {
            review_submitted(st);
            st.active_id = -1;
            st.focused = false;
        }
        return REVIEW_HANDLED;
    }
    if st.composing { return REVIEW_HANDLED; }
    if ev.key[..] == "Enter" || ev.key[..] == "Return" {
        if (ev.mods & kgpui_input::MOD_SHIFT) == 0 { return review_intent(st, doc); }
        review_insert(st, "\n", false);
        return REVIEW_HANDLED;
    }
    if ev.key[..] == "Backspace" { review_backspace(st); return REVIEW_HANDLED; }
    return REVIEW_PASS;
}

fn review_button(c: raster::Canvas&, x: i64, y: i64, w: i64, label: const u8[:], bg: raster::Rgba, ink: raster::Rgba) {
    raster::fill_rounded_rect(c, x, y, w, 26, 6, bg);
    let tx = x + (w - raster::measure_canvas_text(c, label, 11)) / 2;
    raster::draw_text_clipped(c, tx, y + 5, label, 11, ink, x + 3, y, x + w - 3, y + 26);
}

fn review_composer(c: raster::Canvas&, doc: const writer::WriterDocument&, st: const ReviewInput&,
                   left: i64, w: i64, bottom: i64, bar: i64, english: bool, pal: kgpui_theme::Palette) {
    let top = bottom - bar;
    let width = w - left;
    let compact = bar == 38;
    let fh = if compact { 30 } else { 36 };
    let fy = top + (bar - 2 * fh) / 2;
    let border = if st.invalid { pal.red } else if st.focused { pal.blue } else { pal.line_strong };
    raster::fill_rect(c, left + 1, top, width - 1, bar, pal.panel);
    raster::fill_rect(c, left, top, width, 1, pal.line);
    let y = if compact { top + 4 } else { fy };
    raster::fill_rounded_rect(c, left + 10, y, width - 20, fh, 6, border);
    raster::fill_rounded_rect(c, left + 11, y + 1, width - 22, fh - 2, 5, pal.panel);
    let x = left + 18;
    let right = w - 18;
    let line_y = y + (fh - 16) / 2;
    let idx = review_selected(doc, st.active_id);
    let text_y = line_y;
    if st.draft.len == 0 && st.preedit.len == 0 {
        let prompt = if idx >= 0 { if english { "Write a reply" } else { "输入回复" } }
            else { if english { "Add a comment" } else { "输入批注" } };
        raster::draw_text_clipped(c, x, text_y, prompt, 11, pal.muted, x, y, right, y + fh);
    }
    var start = 0;
    for i in st.draft.len { if st.draft[i] == '\n' { start = i + 1; } }
    let draft = st.draft[start..];
    let composition = st.preedit[..];
    let committed_w = raster::measure_canvas_text(c, draft, 11);
    let pending_w = raster::measure_canvas_text(c, composition, 11);
    let tx = min(x, right - committed_w - pending_w - 1);
    let px = tx + committed_w;
    raster::draw_text_clipped(c, tx, text_y, draft, 11, pal.ink, x, y, right, y + fh);
    raster::draw_text_clipped(c, px, text_y, composition, 11, pal.blue, x, y, right, y + fh);
    let caret = px + pending_w;
    if st.composing && pending_w > 0 { raster::fill_rect(c, max(x, px), text_y + 16, caret - max(x, px), 1, pal.blue); }
    if st.focused { raster::fill_rect(c, caret, text_y, 1, 16, pal.blue); }
    if compact { return; }
    let third = (width - 20) / 3;
    let row = bottom - 34;
    let label = if idx >= 0 && doc.comments[idx].resolved { if english { "Reopen" } else { "重新打开" } }
        else { if english { "Resolve" } else { "解决" } };
    let send = if idx >= 0 { if english { "Reply" } else { "回复" } }
        else { if english { "Post" } else { "发布" } };
    let enabled = review_intent(st, doc) != REVIEW_HANDLED;
    review_button(c, left + 10, row, third - 4, if english { "New" } else { "新批注" }, pal.panel_soft, pal.ink);
    review_button(c, left + 10 + third, row, third - 4, label, pal.panel_soft, if idx >= 0 { pal.ink } else { pal.muted });
    review_button(c, left + 10 + 2 * third, row, width - 20 - 2 * third, send,
        if enabled { pal.ink } else { pal.panel_soft }, if enabled { pal.panel } else { pal.muted });
}
