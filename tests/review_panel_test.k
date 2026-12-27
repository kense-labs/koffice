import std;
import koffice_raster;
import kgpui;
import koffice_docx;
import koffice_surface;

fn same_review_area(a: const raster::Canvas&, b: const raster::Canvas&, x: i64, y: i64, w: i64, h: i64) -> bool {
    for r in h {
        let offset = (y + r) * a.stride + x * 4 + 1;
        if a.pixels[offset..offset + 4 * w] != b.pixels[offset..offset + 4 * w] { return false; }
    }
    return true;
}

fn test_review_panel_threads_authors_replies_and_resolution() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Review", "Alex");
    writer::add_paragraph(doc, "Paragraph to review", 20);
    let one = writer::add_comment(doc, "Jane", "/body/p[1]", "Does this look right?");
    let two = writer::add_comment(doc, "Bo", "/body/p[1]", "Second");
    assert(writer::reply_comment(doc, two, "Tina", "Second reply"));
    var a = raster::Canvas { .. };
    var b = raster::Canvas { .. };
    let bg = raster::hex(0x102030);
    assert(raster::init(a, 640, 480, bg));
    assert(raster::init(b, 640, 480, bg));
    let theme = kgpui_theme::THEME_LIGHT;
    let lo = koffice_surface::office_layout(640, 480, false, kgpui_theme::SURFACE_DOCUMENT);
    let top = lo.workspace.y;
    let left = 640 - 312;
    let card = top + 54 + 16 + 17 + 9;
    koffice_surface::render_review_panel(a, doc, theme, true, false, "Sam, Jane");
    assert(writer::reply_comment(doc, one, "Sam", "Looks good."));
    koffice_surface::render_review_panel(b, doc, theme, true, false, "Sam, Jane");
    // Reply is placed under its parent, even though the second thread's reply arrived first.
    assert(same_review_area(a, b, left + 60, card + 9, 165, 54));
    assert(!same_review_area(a, b, left + 60, card + 70, 165, 32));
    assert(raster::get_pixel(b, left + 10, card + 20).r == 0xd6);
    assert(writer::set_comment_resolved(doc, one, true));
    koffice_surface::render_review_panel(a, doc, theme, true, false, "Sam, Jane");
    assert(!same_review_area(a, b, left + 12, top + 22, 200, 17));
    assert(!same_review_area(a, b, 555, card + 9, 65, 15));
    assert(raster::get_pixel(a, left + 10, card + 20).r != 0xd6);
    let pending, total = koffice_surface::review_counts(doc);
    assert(pending == 1 && total == 2);
    doc.comments[1].deleted = true;
    let open, count = koffice_surface::review_counts(doc);
    assert(open == 0 && count == 1);
    koffice_surface::render_review_panel(a, doc, theme, true, false, "Sam, Jane");
    assert(raster::count_non_bg_pixels(a, left + 1, card + 135, 310, 80, raster::hex(0xf5f5f5)) == 0);
    koffice_surface::render_review_panel(b, doc, theme, true, false, "Wei, Jane");
    assert(!same_review_area(a, b, left + 12, top + 70, 180, 17));
    assert(same_review_area(a, b, left + 1, card, 310, 124));
}

fn test_review_panel_locales_and_text_wrapping() {
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb, "assets/fonts"));
    var a = raster::Canvas { .. };
    var b = raster::Canvas { .. };
    assert(raster::init(a, 375, 480, raster::hex(0x101010)));
    assert(raster::init(b, 375, 480, raster::hex(0x101010)));
    assert(kgpui_window::attach_fonts(a, fb));
    assert(kgpui_window::attach_fonts(b, fb));
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "计划", "小林");
    let theme = kgpui_theme::THEME_DARK;
    let lo = koffice_surface::office_layout(375, 480, true, kgpui_theme::SURFACE_DOCUMENT);
    let top = lo.workspace.y;
    koffice_surface::render_review_panel(a, doc, theme, false, true, "");
    koffice_surface::render_review_panel(b, doc, theme, true, true, "");
    assert(!same_review_area(a, b, 75, top + 6, 120, 16));
    assert(!same_review_area(a, b, 75, top + 23, 120, 16));
    assert(raster::get_pixel(a, 100, top + 1).r == 0x17);
    assert(koffice_surface::review_break("林木", 1, 10) == 3);
    assert(koffice_surface::review_break("答复\n正文", 200, 10) == 7);
    assert(koffice_surface::review_paragraph("/body/p[1]") == 0);
    assert(koffice_surface::review_paragraph("/body/p[0]") == -1);
    assert(koffice_surface::review_paragraph("/body/p[x]") == -1);
    writer::add_paragraph(doc, "待审核的正文", 24);
    let id = writer::add_comment(doc, "小林", "/body/p[1]", "第一行\n第二行");
    assert(writer::reply_comment(doc, id, "明月", "已核对"));
    koffice_surface::render_review_panel(a, doc, theme, false, true, "小林、明月");
    let card = top + 96;
    let panel = raster::hex(0x171820);
    assert(raster::count_non_bg_pixels(a, 75, top + 70, 100, 17, raster::hex(0x1e2028)) > 0);
    assert(raster::count_non_bg_pixels(a, 122, card + 10, 45, 16, panel) > 0);
    assert(raster::count_non_bg_pixels(a, 122, card + 26, 80, 14, panel) > 0);
    assert(raster::count_non_bg_pixels(a, 122, card + 64, 50, 16, panel) > 0);
    assert(raster::count_non_bg_pixels(a, 131, card + 90, 50, 14, raster::hex(0x1e2028)) > 0);
    assert(raster::count_non_bg_pixels(a, 131, card + 107, 60, 13, raster::hex(0x1e2028)) > 0);
}

fn test_review_panel_narrow_high_dpi_clip_and_close_hit() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Narrow", "Bo");
    let id = writer::add_comment(doc, "Long reviewer name", "/body/p[1]", "A very long comment that wraps onto multiple lines\nA new line");
    for i in 8 { assert(writer::reply_comment(doc, id, "Bo", "A detailed reply")); }
    var c = raster::Canvas { .. };
    let bg = raster::hex(0x345678);
    c.dpr = 2;
    for i in 5 {
        let w = if i == 0 { 375 } else if i == 1 { 232 } else if i == 2 { 160 } else if i == 3 { 28 } else { 1 };
        let h = if i == 0 { 320 } else if i == 1 { 238 } else if i == 2 { 170 } else { 114 };
        let collapsed = i != 4;
        assert(raster::init(c, w, h, bg));
        koffice_surface::render_review_panel(c, doc, kgpui_theme::THEME_DARK, false, collapsed, "Bo, Sam");
        let lo = koffice_surface::office_layout(w, h, collapsed, kgpui_theme::SURFACE_DOCUMENT);
        let top = lo.workspace.y;
        let left = max(0, w - 312);
        assert(raster::count_non_bg_pixels(c, 0, 0, left * 2, h * 2, bg) == 0);
        assert(raster::count_non_bg_pixels(c, 0, 0, w * 2, top * 2, bg) == 0);
        assert(raster::count_non_bg_pixels(c, 0, lo.status_bar.y * 2, w * 2, lo.status_bar.h * 2, bg) == 0);
        if i < 3 {
            assert(raster::get_pixel(c, left * 2, top * 2).r == 0x3a);
            assert(koffice_surface::review_close_hit(w - 22, top + 23, w, h, collapsed));
            assert(!koffice_surface::review_close_hit(w - 8, top + 23, w, h, collapsed));
            assert(!koffice_surface::review_close_hit(w - 22, top + 37, w, h, collapsed));
        } else { assert(!koffice_surface::review_close_hit(w - 22, top + 23, w, h, collapsed)); }
    }
}

fn review_click(st: koffice_surface::ReviewInput&, doc: const writer::WriterDocument&, x: i64, y: i64) -> i64 {
    let ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: x, y: y, .. };
    return koffice_surface::review_panel_event(st, doc, ev, 1280, 800, false, "Alex, 林");
}

fn review_key(st: koffice_surface::ReviewInput&, doc: const writer::WriterDocument&, key: const u8[:]) -> i64 {
    var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, .. };
    ev.key.append(key);
    return koffice_surface::review_panel_event(st, doc, ev, 1280, 800, false, "Alex, 林");
}

fn review_text(st: koffice_surface::ReviewInput&, doc: const writer::WriterDocument&, kind: i64, text: const u8[:]) -> i64 {
    var ev = kgpui_input::UiEvent { kind: kind, .. };
    ev.text.append(text);
    return koffice_surface::review_panel_event(st, doc, ev, 1280, 800, false, "Alex, 林");
}

fn test_review_click_reply_resolve_reopen_and_new_comment() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Review", "Alex");
    let id = writer::add_comment(doc, "Al", "/body/p[1]", "First");
    assert(writer::reply_comment(doc, id, "Li", "OK"));
    let second = writer::add_comment(doc, "Li", "/body/p[1]", "Second");
    doc.comments[1].id = 0;
    var st = koffice_surface::ReviewInput { .. };
    let lo = koffice_surface::office_layout(1280, 800, false, kgpui_theme::SURFACE_DOCUMENT);
    let card = lo.workspace.y + 96;
    let bottom = lo.status_bar.y;
    let row = bottom - 22;
    assert(review_click(st, doc, 990, card + 96) == koffice_surface::REVIEW_HANDLED);
    assert(st.active_id == id && st.focused);
    assert(review_click(st, doc, 990, card + 127) == koffice_surface::REVIEW_HANDLED);
    assert(st.active_id == id); // The 10px gap is outside either card.
    assert(review_click(st, doc, 990, card + 134) == koffice_surface::REVIEW_HANDLED);
    assert(st.active_id == 0 && second != 0);
    assert(review_click(st, doc, 1130, row) == koffice_surface::REVIEW_RESOLVE);
    assert(writer::set_comment_resolved(doc, 0, true));
    assert(review_click(st, doc, 1130, row) == koffice_surface::REVIEW_REOPEN);
    assert(writer::set_comment_resolved(doc, 0, false));
    assert(review_text(st, doc, kgpui_input::EVT_TEXT_INPUT, "Review reply") == koffice_surface::REVIEW_HANDLED);
    assert(review_click(st, doc, 1234, row) == koffice_surface::REVIEW_REPLY);
    assert(st.draft[..] == "Review reply");
    assert(writer::reply_comment(doc, st.active_id, "林", st.draft[..]));
    koffice_surface::review_submitted(st);
    assert(st.draft.len == 0 && doc.replies[1].comment_id == 0);
    assert(review_click(st, doc, 1020, row) == koffice_surface::REVIEW_HANDLED);
    assert(st.active_id == -1 && st.focused);
    assert(review_click(st, doc, 1234, row) == koffice_surface::REVIEW_HANDLED);
    assert(review_text(st, doc, kgpui_input::EVT_IME_COMMIT, "新批注") == koffice_surface::REVIEW_HANDLED);
    assert(review_click(st, doc, 1234, row) == koffice_surface::REVIEW_ADD);
    assert(st.draft[..] == "新批注");
    assert(review_click(st, doc, 1234, row) == koffice_surface::REVIEW_ADD);
    koffice_surface::review_submitted(st);
    let wheel = kgpui_input::UiEvent { kind: kgpui_input::EVT_WHEEL, x: 1030, y: card + 12, delta_y: -6, .. };
    assert(koffice_surface::review_panel_event(st, doc, wheel, 1280, 800, false, "Alex, 林") == koffice_surface::REVIEW_HANDLED);
    assert(koffice_surface::review_card_at(doc, st, 990, card + 5, 1280, 800, false, "Alex, 林") == 0);
    assert(review_click(st, doc, 1258, lo.workspace.y + 23) == koffice_surface::REVIEW_CLOSE);
    assert(!st.focused);
}

fn test_review_input_ime_atomic_limits_and_grapheme_backspace() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Review", "Alex");
    var st = koffice_surface::ReviewInput { .. };
    assert(review_text(st, doc, kgpui_input::EVT_TEXT_INPUT, "outside") == koffice_surface::REVIEW_PASS);
    assert(review_click(st, doc, 1000, 712) == koffice_surface::REVIEW_HANDLED);
    assert(st.focused && st.draft.len == 0);
    assert(review_text(st, doc, kgpui_input::EVT_IME_PREEDIT, "zh") == koffice_surface::REVIEW_HANDLED);
    assert(review_text(st, doc, kgpui_input::EVT_IME_PREEDIT, "zhong") == koffice_surface::REVIEW_HANDLED);
    assert(st.preedit[..] == "zhong" && st.draft.len == 0 && st.composing);
    assert(review_key(st, doc, "Enter") == koffice_surface::REVIEW_HANDLED);
    assert(review_click(st, doc, 1234, 750) == koffice_surface::REVIEW_HANDLED);
    assert(review_text(st, doc, kgpui_input::EVT_IME_COMMIT, "中") == koffice_surface::REVIEW_HANDLED);
    assert(!st.composing && st.preedit.len == 0 && st.draft[..] == "中");
    assert(review_text(st, doc, kgpui_input::EVT_IME_PREEDIT, "wen") == koffice_surface::REVIEW_HANDLED);
    assert(review_text(st, doc, kgpui_input::EVT_IME_CANCEL, "") == koffice_surface::REVIEW_HANDLED);
    assert(st.draft[..] == "中" && !st.composing);
    assert(review_text(st, doc, kgpui_input::EVT_TEXT_INPUT, "👩‍💻") == koffice_surface::REVIEW_HANDLED);
    assert(review_key(st, doc, "Backspace") == koffice_surface::REVIEW_HANDLED);
    assert(st.draft[..] == "中");
    assert(review_key(st, doc, "Enter") == koffice_surface::REVIEW_ADD);
    var too_big: u8[>..] = [];
    for i in 254 { too_big.push('x'); }
    assert(review_text(st, doc, kgpui_input::EVT_TEXT_INPUT, too_big[..]) == koffice_surface::REVIEW_HANDLED);
    assert(st.invalid && st.draft[..] == "中");
    assert(review_key(st, doc, "Enter") == koffice_surface::REVIEW_HANDLED);
    assert(review_key(st, doc, "Escape") == koffice_surface::REVIEW_HANDLED);
    assert(!st.focused && !st.invalid && st.draft.len == 0);
    assert(review_click(st, doc, 950, 712) == koffice_surface::REVIEW_PASS);
    assert(doc.comments.len == 0 && doc.blocks.len == 0);
}

fn test_review_panel_composer_visual_clip_and_focus() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Review", "Alex");
    let id = writer::add_comment(doc, "林", "/body/p[1]", "A comment");
    var st = koffice_surface::ReviewInput { active_id: id, focused: true, .. };
    koffice_surface::review_insert(st, "输入", false);
    koffice_surface::review_insert(st, "pinyin", true);
    var c = raster::Canvas { .. };
    let bg = raster::hex(0x112233);
    c.dpr = 2;
    for i in 2 {
        let h = if i == 0 { 600 } else { 240 };
        let lo = koffice_surface::office_layout(375, h, false, kgpui_theme::SURFACE_DOCUMENT);
        assert(raster::init(c, 375, h, bg));
        koffice_surface::render_review_panel_input(c, doc, kgpui_theme::THEME_LIGHT, false, false, "林", st);
        assert(raster::count_non_bg_pixels(c, 0, 0, 126, h * 2, bg) == 0);
        assert(raster::count_non_bg_pixels(c, 0, lo.status_bar.y * 2, 750, 80, bg) == 0);
        let y = lo.status_bar.y - (if i == 0 { 78 } else { 34 });
        assert(raster::get_pixel(c, 220, y * 2).b == 0xe8);
        if i == 0 {
            assert(raster::get_pixel(c, 600, 2 * (lo.status_bar.y - 25)).r == 0xf5);
            koffice_surface::review_insert(st, "拼音", false);
            koffice_surface::render_review_panel_input(c, doc, kgpui_theme::THEME_LIGHT, false, false, "林", st);
            assert(raster::get_pixel(c, 600, 2 * (lo.status_bar.y - 25)).r == 0x17);
        }
    }
}
