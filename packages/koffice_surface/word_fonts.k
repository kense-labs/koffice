// Search the families distributed with the desktop editor. Labels are the
// actual name-table families written to Word, independent of UI language.
namespace word_fonts;
import std;
import kgpui;
import koffice_raster;
import koffice_grapheme;
import koffice_docx;

const NAMES: const u8[:][5] = ["Noto Sans","Noto Sans S Chinese","Noto Sans Hebrew","Noto Naskh Arabic","Noto Emoji"];
const TERMS: const u8[:][5] = ["latin sans-serif 西文 无衬线","中文字体 简体中文 hans chinese",
    "希伯来语 hebrew","阿拉伯语 arabic","表情符号 emoji"];
const CANCEL: i64 = -1;
const WIDTH: i64 = 216;

struct Picker {
    open: bool = false,
    focus: bool = false,
    composing: bool = false,
    query: u8[..64] = "",
    row: i64 = 0,
}

fn popup_left(width: i64, trigger: i64) -> i64
    requires viewport: width >= 320 && width <= 4096
    ensures visible: result >= 4 && result <= width-220
    ensures aligned: trigger < 4 || trigger > width-220 || result == trigger
    ensures right_edge: trigger <= width-220 || result == width-220
{
    if trigger < 4 { return 4; }
    if trigger > width-220 { return width-220; }
    return trigger;
}

fn move_row(row: i64, count: i64, down: bool) -> i64
    requires list: count >= 0 && count <= 5
    ensures bounded: result >= 0 && result <= 4
    ensures available: count == 0 || result < count
    ensures empty: count != 0 || result == 0
    ensures next: !down || row < 0 || row >= count-1 || result == row+1
    ensures previous: down || row <= 0 || row >= count || result == row-1
{
    if count <= 1 || row < 0 || row >= count { return 0; }
    if down { return if row == count-1 { 0 } else { row+1 }; }
    return if row == 0 { count-1 } else { row-1 };
}

fn matches(query: const u8[:], ids: i64[>..]&) {
    ids.clear();
    var needle = str(query);
    to_lower(needle[..]);
    for name,i in NAMES {
        var words = str(name," ",TERMS[i]);
        to_lower(words[..]);
        if needle.len == 0 || find(words[..],needle[..]) >= 0 { ids.push(i); }
    }
}

// Slots follow kgpui_window::attach_fonts. Unsupported glyphs retain the
// normal fallback chain, including composed emoji.
// Also maps common WPS / Microsoft Office / GB-T 9704 Chinese & Latin families
// deterministically to the closest bundled face slot (0=Latin, 3=SC CJK, 4=Emoji).
fn face(name: const u8[:]) -> i64 {
    let slots: i64[5] = [0,3,2,1,4];
    if name.len == 0 { return -1; }
    for family,i in NAMES { if name == family { return slots[i]; } }
    // Common Chinese official document & WPS/Office CJK families -> Noto Sans S Chinese (slot 3)
    if name == "宋体" || name == "SimSun" || name == "新宋体" || name == "NSimSun" ||
       name == "黑体" || name == "SimHei" || name == "微软雅黑" || name == "Microsoft YaHei" ||
       name == "楷体" || name == "KaiTi" || name == "楷体_GB2312" ||
       name == "仿宋" || name == "FangSong" || name == "仿宋_GB2312" ||
       name == "方正小标宋简体" || name == "方正仿宋_GBK" || name == "方正黑体_GBK" ||
       name == "华文宋体" || name == "华文黑体" || name == "华文楷体" ||
       name == "思源黑体" || name == "思源宋体" || name == "Source Han Sans SC" ||
       name == "Source Han Serif SC" || name == "PingFang SC" || name == "苹方" ||
       name == "Noto Serif SC" || name == "Noto Sans SC" || name == "Noto Sans CJK SC" {
        return 3;
    }
    // Common Office Latin families -> Noto Sans (slot 0)
    if name == "Calibri" || name == "Cambria" || name == "Arial" || name == "Times New Roman" ||
       name == "Segoe UI" || name == "Helvetica" || name == "Helvetica Neue" ||
       name == "Consolas" || name == "Courier New" || name == "Georgia" || name == "Verdana" ||
       name == "Tahoma" || name == "Trebuchet MS" || name == "DengXian" || name == "等线" {
        return if name == "DengXian" || name == "等线" { 3 } else { 0 };
    }
    if name == "Apple Color Emoji" || name == "Segoe UI Emoji" { return 4; }
    return -1;
}

fn face_at(spans: const docx_format::Span[:], paragraph: i64, at: i64) -> i64 {
    var lo = 0;
    var hi = spans.len;
    while lo < hi {
        let mid = lo+(hi-lo)/2;
        let s = spans[mid];
        if s.paragraph < paragraph || (s.paragraph == paragraph && s.first+s.count <= at) { lo = mid+1; }
        else { hi = mid; }
    }
    if lo == spans.len || spans[lo].paragraph != paragraph || spans[lo].first > at { return -1; }
    return face(spans[lo].family[..]);
}

fn selected(spans: const docx_format::Span[:], paragraph: i64, anchor: i64, head: i64) -> i64 {
    if paragraph < 1 || head == anchor { return -1; }
    var at = min(anchor,head);
    let end = max(anchor,head);
    var chosen = -1;
    for span in spans {
        if span.paragraph != paragraph || span.first+span.count <= at { continue; }
        if span.first > at || span.family.len == 0 { return -1; }
        var id = -1;
        for name,i in NAMES { if span.family[..] == name { id = i; break; } }
        if id < 0 || (chosen >= 0 && chosen != id) { return -1; }
        chosen = id;
        at = span.first+span.count;
        if at >= end { return chosen; }
    }
    return -1;
}

// 0 keeps the menu open. A positive result is a one-based family ID.
fn event(d: Picker&, x: i64, ev: const kgpui_input::UiEvent&) -> i64 {
    if ev.kind == kgpui_input::EVT_IME_PREEDIT { d.composing = true; return 0; }
    if ev.kind == kgpui_input::EVT_IME_CANCEL { d.composing = false; return 0; }
    if ev.kind == kgpui_input::EVT_IME_COMMIT { d.composing = false; }
    if d.composing { return 0; }
    var ids: i64[>..] = [];
    matches(d.query[..],ids);
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        if ev.x < x || ev.x >= x+WIDTH || ev.y < 68 || ev.y >= 98+22*ids.len { return CANCEL; }
        if ev.y >= 98 { return ids[(ev.y-98)/22]+1; }
    } else if ev.kind == kgpui_input::EVT_KEY_DOWN {
        let k = ev.key[..];
        if k == "Escape" || k == "Tab" { return CANCEL; }
        if ev.mods != 0 { return 0; }
        if k == "ArrowDown" || k == "ArrowUp" { d.row = move_row(d.row,ids.len,k == "ArrowDown"); }
        if k == "Enter" && d.row >= 0 && d.row < ids.len { return ids[d.row]+1; }
        if k == "Backspace" && d.query.len > 0 {
            var stops: i64[>..] = [];
            grapheme::offsets(d.query[..],stops);
            if stops.len > 1 { while d.query.len > stops[stops.len-2] { d.query.pop(); } }
            d.row = 0;
        }
    } else if ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT {
        if ev.text.len <= 64-d.query.len { d.query.append(ev.text[..]); d.row = 0; }
    }
    return 0;
}

fn render(c: raster::Canvas&, x: i64, d: Picker, p: kgpui_theme::Palette, en: bool) {
    var ids: i64[>..] = [];
    matches(d.query[..],ids);
    let h = 34+22*max(1,ids.len);
    raster::fill_rounded_rect(c,x,68,WIDTH,h,6,p.panel);
    raster::stroke_rounded_rect(c,x,68,WIDTH,h,6,1,p.line_strong);
    raster::fill_rounded_rect(c,x+5,72,WIDTH-10,23,4,p.panel_soft);
    raster::stroke_rounded_rect(c,x+5,72,WIDTH-10,23,4,1,p.blue);
    if d.query.len == 0 {
        raster::draw_text(c,x+12,76,if en { "Search fonts" } else { "搜索字体" },12,p.muted);
    } else {
        let left = min(x+12,x+WIDTH-14-raster::measure_canvas_text(c,d.query[..],12));
        raster::draw_text_clipped(c,left,76,d.query[..],12,p.ink,x+9,72,x+WIDTH-10,95);
    }
    if ids.len == 0 { raster::draw_text(c,x+12,101,if en { "No matches" } else { "无匹配字体" },12,p.muted); }
    for id,i in ids {
        let top = 98+i*22;
        if i == d.row { raster::fill_rounded_rect(c,x+4,top,WIDTH-8,22,4,p.panel_strong); }
        raster::draw_text(c,x+12,top+3,NAMES[id],12,if i == d.row { p.blue } else { p.ink });
    }
}
