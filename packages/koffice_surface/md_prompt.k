// Single-line Markdown link and image fields. Offsets are UTF-8 byte
// boundaries within a draft. The document's UTF-16 selection stays separate.
namespace koffice_surface;
import std;
import text.unicode;
import koffice_raster;
import koffice_raster.shadow;
import kgpui;
import koffice_markdown;
import koffice_grapheme;
import .review_panel;

struct MarkdownPrompt {
    kind: u8[..12] = "",
    label: ReviewInput = ReviewInput { .. },
    url: ReviewInput = ReviewInput { .. },
    on_url: bool = true,
    invalid: bool = false,
    caret: i64 = 0,
    anchor: i64 = 0,
}

fn md_prompt_frame(w: i64, h: i64) -> i64, i64, i64 {
    let width = min(416,w-24);
    return (w-width)/2,max(0,(h-218)/2),width;
}

fn prompt_replacement(size: i64, lo: i64, hi: i64, added: i64) -> i64
    requires span: size >= 0 && size <= 256 && lo >= 0 && lo <= hi && hi <= size && added >= 0 && added <= 256
    ensures rejected: (result == -1) == (size-hi+lo+added > 256)
    ensures count: result < 0 || result == size-(hi-lo)+added
    ensures capacity: result >= -1 && result <= 256
    ensures cursor: result < 0 || (lo+added >= 0 && lo+added <= result)
{
    let count = size-hi+lo+added;
    if count > 256 { return -1; }
    return count;
}

fn prompt_scroll(caret_px: i64, visible: i64) -> i64
    requires valid: caret_px >= 0 && visible > 0
    ensures nonnegative: result >= 0
    ensures fits: caret_px-result >= 0 && caret_px-result <= visible
    ensures no_scroll: caret_px > visible || result == 0
    ensures right_edge: caret_px <= visible || caret_px-result == visible
{
    if caret_px <= visible { return 0; }
    return caret_px-visible;
}

fn prompt_focus(p: MarkdownPrompt&, url: bool) {
    p.on_url = url;
    p.anchor = 0;
    p.caret = if url { p.url.draft.len } else { p.label.draft.len };
}

fn prompt_change(p: MarkdownPrompt&, field: ReviewInput&, lo: i64, hi: i64, added: const u8[:]) {
    field.preedit.clear();
    field.composing = false;
    field.invalid = true;
    if added.len > 256 || !unicode::valid_utf8(added) { return; }
    for b in added { if b < 32 || b == 127 { return; } }
    let n = prompt_replacement(field.draft.len,lo,hi,added.len);
    if n < 0 { return; }
    var next: u8[..256] = [];
    next.append(field.draft[..lo]);
    next.append(added);
    next.append(field.draft[hi..]);
    field.draft = next;
    field.invalid = false;
    // Inserting ZWJ or removing a separator can join adjacent graphemes.
    var stops: i64[>..] = [];
    grapheme::offsets(next[..],stops);
    for end in stops {
        if end >= lo+added.len { p.caret = end; p.anchor = end; break; }
    }
}

fn prompt_field_render(c: raster::Canvas&, p: MarkdownPrompt, x: i64, y: i64, w: i64,
                       url: bool, pal: kgpui_theme::Palette) {
    let f = if url { p.url } else { p.label };
    let active = url == p.on_url;
    let lo = if active { min(p.anchor,p.caret) } else { 0 };
    let hi = if active { max(p.anchor,p.caret) } else { 0 };
    var text: u8[..512] = [];
    if f.composing {
        text.append(f.draft[..lo]);
        text.append(f.preedit[..]);
        text.append(f.draft[hi..]);
    } else { text.append(f.draft[..]); }
    let end = if !active { 0 } else if f.composing { lo+f.preedit.len } else { p.caret };
    let pen = raster::measure_canvas_text(c,text[..end],14);
    let origin = x+6-prompt_scroll(pen,w-14);
    let right = x+w-4;
    raster::fill_rounded_rect(c,x,y,w,32,5,pal.bg);
    raster::stroke_rounded_rect(c,x,y,w,32,5,1,if active { pal.blue } else { pal.line_strong });
    if active && (lo < hi || f.composing) {
        let a = max(x+4,origin+raster::measure_canvas_text(c,text[..lo],14));
        let b = min(right,origin+raster::measure_canvas_text(c,text[..(if f.composing { end } else { hi })],14));
        if b > a {
            if f.composing { raster::fill_rect(c,a,y+24,b-a,1,pal.blue); }
            else { raster::fill_rect(c,a,y+5,b-a,22,pal.panel_strong); }
        }
    }
    raster::draw_text_clipped(c,origin,y+7,text[..],14,pal.ink,x+4,y,right,y+32);
    if active && (f.composing || lo == hi) { raster::fill_rect(c,origin+pen,y+6,1,20,pal.ink); }
}

fn md_prompt_render(c: raster::Canvas&, width: i64, height: i64, p: MarkdownPrompt, pal: kgpui_theme::Palette, en: bool) {
    let x,y,w = md_prompt_frame(width,height);
    raster::box_shadow(c,x,y,w,218,0,6,18,raster::rgba(15,23,42,if pal.dark { 96 } else { 32 }));
    raster::fill_rounded_rect(c,x,y,w,218,10,pal.panel);
    raster::stroke_rounded_rect(c,x,y,w,218,10,1,pal.line_strong);
    let title = if p.kind[..] == "image" { if en { "Insert image" } else { "插入图片" } }
        else { if en { "Link" } else { "链接" } };
    raster::draw_text(c,x+18,y+15,title,16,pal.ink);
    raster::button_text(c,x+w-70,y+6,70,30,if en { "Close" } else { "关闭" },13,pal.body);
    for i in 2 {
        let row = y+50+i*46;
        raster::draw_text(c,x+16,row+7,if i == 1 { "URL" } else if en { "Text" } else { "文字" },13,pal.body);
        prompt_field_render(c,p,x+66,row,w-84,i == 1,pal);
    }
    if p.invalid { raster::draw_text(c,x+16,y+139,if en { "Invalid link or text" } else { "请检查地址和文字" },13,pal.red); }
    raster::button_text(c,x+w-172,y+170,76,34,if en { "Cancel" } else { "取消" },14,pal.body);
    raster::fill_rounded_rect(c,x+w-90,y+170,72,34,6,pal.panel_strong);
    raster::button_text(c,x+w-90,y+170,72,34,if en { "OK" } else { "确定" },14,pal.ink);
}

fn prompt_point(p: MarkdownPrompt&, c: const raster::Canvas&, pos: i64, w: i64, url: bool, extend: bool) {
    let same = url == p.on_url;
    let f = if url { p.url } else { p.label };
    let pen = if same { raster::measure_canvas_text(c,f.draft[..p.caret],14) } else { 0 };
    let target = pos-6+prompt_scroll(pen,w-14);
    var stops: i64[>..] = [];
    grapheme::offsets(f.draft[..],stops);
    var last = 0;
    p.caret = 0;
    for end in stops {
        let advance = raster::measure_canvas_text(c,f.draft[..end],14);
        if target < (last+advance+1)/2 { break; }
        p.caret = end;
        last = advance;
    }
    p.on_url = url;
    if !extend || !same { p.anchor = p.caret; }
}

// 0 keeps the dialog open, 1 cancels, 2 requests validation and a single edit.
fn md_prompt_event(p: MarkdownPrompt&, ev: const kgpui_input::UiEvent&, width: i64, height: i64,
                   c: const raster::Canvas&) -> i64 {
    var f = if p.on_url { p.url } else { p.label };
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        let x,y,w = md_prompt_frame(width,height);
        let dx = ev.x-x;
        let dy = ev.y-y;
        if dx < 0 || dx >= w { return 0; }
        if dy >= 6 && dy <= 36 && dx >= w-70 { return 1; }
        if dy >= 170 && dy <= 204 && dx >= w-172 && dx < w-96 { return 1; }
        if f.composing { return 0; }
        if dy >= 170 && dy <= 204 && dx >= w-90 && dx < w-18 { return 2; }
        if dx >= 66 && dx < w-18 && ((dy >= 50 && dy < 82) || (dy >= 96 && dy < 128)) {
            prompt_point(p,c,dx-66,w-84,dy >= 96,(ev.mods & kgpui_input::MOD_SHIFT) != 0);
        }
        return 0;
    }
    var lo = min(p.anchor,p.caret);
    var hi = max(p.anchor,p.caret);
    if ev.kind == kgpui_input::EVT_KEY_DOWN {
        let key = ev.key[..];
        if f.composing { return 0; }
        if key == "Escape" { return 1; }
        if key == "Enter" { return 2; }
        if key == "Tab" { prompt_focus(p,!p.on_url); return 0; }
        let command = (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0;
        if command && (key == "A" || key == "a") { prompt_focus(p,p.on_url); return 0; }
        let extend = (ev.mods & kgpui_input::MOD_SHIFT) != 0;
        var stops: i64[>..] = [];
        grapheme::offsets(f.draft[..],stops);
        var prev = 0;
        var next = f.draft.len;
        for end in stops {
            if end < p.caret { prev = end; }
            if end > p.caret { next = end; break; }
        }
        if key == "Backspace" || key == "Delete" {
            if lo == hi {
                if key == "Backspace" { lo = prev; } else { hi = next; }
            }
            prompt_change(p,f,lo,hi,"");
        } else {
            if key == "Home" || (command && key == "ArrowLeft") { p.caret = 0; }
            else if key == "End" || (command && key == "ArrowRight") { p.caret = f.draft.len; }
            else if key == "ArrowLeft" { p.caret = if !extend && lo != hi { lo } else { prev }; }
            else if key == "ArrowRight" { p.caret = if !extend && lo != hi { hi } else { next }; }
            else { return 0; }
            if !extend { p.anchor = p.caret; }
            return 0;
        }
    } else if ev.kind == kgpui_input::EVT_IME_CANCEL {
        f.composing = false;
        f.preedit.clear();
    } else if ev.kind == kgpui_input::EVT_IME_PREEDIT {
        review_insert(f,ev.text[..],true);
    } else if ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT {
        if ev.text.len > 0 { prompt_change(p,f,lo,hi,ev.text[..]); }
        else { f.composing = false; f.preedit.clear(); }
    } else { return 0; }
    if p.on_url { p.url = f; } else { p.label = f; }
    p.invalid = p.label.invalid || p.url.invalid || (p.url.draft.len > 0 && !markdown::validate_url(p.url.draft[..]));
    return 0;
}
