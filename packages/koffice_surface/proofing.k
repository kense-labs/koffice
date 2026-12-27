// A local Word selection owns its draft until the user applies or cancels.
namespace word_proofing;
import std;
import kgpui;
import koffice_docx;
import koffice_raster;

const DIALOG: i64 = 7;
const STATUS_BUTTON: i64 = 1;
const REVIEW_BUTTON: i64 = 2;
const CANCEL: i64 = -1;
const APPLY: i64 = 1;
const STYLE_FOCUS: i64 = 1;
const APPLY_FOCUS: i64 = 2;
const CANCEL_FOCUS: i64 = 3;
const TAGS: const u8[:][12] = ["en-US","en-GB","zh-CN","zh-TW","ja-JP","ko-KR",
    "ar-SA","he-IL","fr-FR","de-DE","es-ES","x-none"];

struct Draft {
    text: u8[..35] = "",
    mixed: bool = false,
    inherit_style: bool = false,
    selected: bool = true,
    expanded: bool = true,
    composing: bool = false,
    focus: i64 = 0,
    index: i64 = 0,
    offset: i64 = 0,
    invalid: bool = false,
    unsupported: bool = false,
}

struct Layout {
    x: i64,
    y: i64,
    width: i64,
    rows: i64,
    buttons: i64,
}

fn layout(width: i64, height: i64) -> Layout {
    let w = min(388,width-20);
    let rows = min(TAGS.len,max(1,(height-176)/24));
    let h = rows*24+156;
    let y = (height-h)/2;
    return Layout { x:(width-w)/2, y:y, width:w, rows:rows, buttons:y+h-46 };
}

fn has_selection(paragraph: i64, caret: i64, anchor: i64) -> bool
    ensures valid_paragraph: !result || paragraph > 0
    ensures nonempty: !result || caret != anchor
    ensures selected: paragraph <= 0 || caret == anchor || result
{
    return paragraph > 0 && caret != anchor;
}

fn button(width: i64, height: i64) -> i64,i64 {
    if width <= 420 { return 10,height-20; }
    return width-290,height-25;
}

fn trigger(width: i64, height: i64, ev: const kgpui_input::UiEvent&) -> bool {
    let x,y = button(width,height);
    return ev.kind == kgpui_input::EVT_MOUSE_DOWN && ev.x >= x && ev.x < x+98 && ev.y >= y && ev.y < y+20;
}

fn next_focus(focus: i64, backwards: bool) -> i64
    ensures in_range: result >= 0 && result <= 3
    ensures tab_from_field: focus != 0 || backwards || result == 1
    ensures forward: backwards || focus < 0 || focus >= 3 || result == focus+1
    ensures reverse: !backwards || focus <= 0 || focus > 3 || result == focus-1
    ensures wrap: backwards || focus != 3 || result == 0
    ensures back_wrap: !backwards || focus != 0 || result == 3
{
    if focus < 0 || focus > 3 { return 0; }
    if backwards { return if focus == 0 { 3 } else { focus-1 }; }
    return if focus == 3 { 0 } else { focus+1 };
}

fn follow_style(d: Draft&) {
    d = Draft { inherit_style:true, expanded:false, index:-1, .. };
}

fn choose(d: Draft&) {
    d.inherit_style = false;
    d.text.clear();
    d.text.append(TAGS[d.index]);
    d.mixed = false;
    d.selected = true;
    d.invalid = false;
    d.expanded = false;
}

fn close_hit(dx: i64, dy: i64) -> bool
    ensures horizontal: !result || (dx >= 12 && dx < 68)
    ensures vertical: !result || (dy >= 4 && dy < 33)
    ensures reachable: dx < 12 || dx >= 68 || dy < 4 || dy >= 33 || result
{
    return dx >= 12 && dx < 68 && dy >= 4 && dy < 33;
}

fn event(d: Draft&, box: Layout, ev: const kgpui_input::UiEvent&) -> i64 {
    let key = ev.key[..];
    if ev.kind == kgpui_input::EVT_IME_PREEDIT { d.composing = true; return 0; }
    if ev.kind == kgpui_input::EVT_IME_CANCEL { d.composing = false; return 0; }
    if ev.kind == kgpui_input::EVT_IME_COMMIT { d.composing = false; }
    if d.composing { return 0; }
    let right = box.x+box.width;
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        if ev.x < box.x || ev.x >= right || ev.y < box.y || ev.y >= box.buttons+46 { return CANCEL; }
        if close_hit(right-1-ev.x,ev.y-box.y) { return CANCEL; }
        if ev.y >= box.buttons && ev.y < box.buttons+30 {
            if ev.x >= right-198 && ev.x < right-112 { return CANCEL; }
            if ev.x >= right-102 && ev.x < right-16 && !d.unsupported { return APPLY; }
        }
        if ev.x < box.x+16 || ev.x >= right-16 || d.unsupported { return 0; }
        if ev.x >= right-102 && ev.y >= box.y+35 && ev.y < box.y+61 {
            follow_style(d);
        } else if ev.y >= box.y+66 && ev.y < box.y+96 {
            d.focus = 0;
            d.selected = true;
            d.expanded = !d.expanded;
        } else if d.expanded && ev.y >= box.y+100 && ev.y < box.y+100+box.rows*24 {
            d.index = min(d.offset,TAGS.len-box.rows)+(ev.y-box.y-100)/24;
            choose(d);
        }
        return 0;
    }
    if ev.kind == kgpui_input::EVT_WHEEL && d.expanded {
        d.offset = clamp(d.offset+(if ev.delta_y > 0 { -1 } else { 1 }),0,TAGS.len-box.rows);
        return 0;
    }
    if ev.kind == kgpui_input::EVT_KEY_DOWN {
        if key == "Escape" {
            if !d.expanded { return CANCEL; }
            d.expanded = false;
        } else if key == "Tab" {
            d.expanded = false;
            if !d.unsupported { d.focus = next_focus(d.focus,(ev.mods & kgpui_input::MOD_SHIFT) != 0); }
        } else if key == "Enter" || key == "Return" || (key == " " && d.focus != 0) {
            if d.focus == CANCEL_FOCUS { return CANCEL; }
            if d.focus == STYLE_FOCUS { follow_style(d); return 0; }
            if d.expanded {
                if d.index >= 0 { choose(d); }
                d.expanded = false;
                return 0;
            }
            return APPLY;
        } else if d.focus == 0 {
            if key == "ArrowDown" || key == "ArrowUp" {
                d.index = clamp(d.index+(if key == "ArrowDown" { 1 } else { -1 }),0,TAGS.len-1);
                d.expanded = true;
                d.offset = clamp(d.offset,max(0,d.index-box.rows+1),min(TAGS.len-box.rows,d.index));
            } else if (key == "a" || key == "A") && (ev.mods & (kgpui_input::MOD_CTRL | kgpui_input::MOD_CMD)) != 0 {
                d.selected = true;
            } else if key == "Backspace" || key == "Delete" {
                d.inherit_style = false;
                if d.selected { d.text.clear(); }
                else if d.text.len > 0 { d.text.pop(); }
                d.index = -1;
                d.mixed = false;
                d.selected = false;
                d.invalid = false;
                d.expanded = false;
            }
        }
    } else if d.focus == 0 && (ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT) {
        d.inherit_style = false;
        d.expanded = false;
        d.index = -1;
        d.mixed = false;
        if d.selected { d.text.clear(); d.selected = false; d.invalid = false; }
        if d.text.len+ev.text.len > 35 { d.invalid = true; return 0; }
        for ch in ev.text { if !ascii::is_alnum(ch) && ch != '-' { d.invalid = true; return 0; } }
        d.text.append(ev.text[..]);
    }
    return 0;
}

fn render(c: raster::Canvas&, box: Layout, d: Draft, p: kgpui_theme::Palette, en: bool) {
    let x = box.x+16;
    let y = box.y;
    let right = box.x+box.width;
    let width = box.width-32;
    let h = box.buttons+46-y;
    raster::fill_rounded_rect(c,box.x,y,box.width,h,8,p.panel);
    raster::stroke_rect(c,box.x,y,box.width,h,1,p.line_strong);
    raster::draw_text(c,x,y+14,if en { "Set proofing language" } else { "设置校对语言" },15,p.ink);
    let close = if en { "Close" } else { "关闭" };
    raster::draw_text(c,right-40-raster::measure_canvas_text(c,close,13)/2,y+11,close,13,p.blue);
    let caption = if en { if width < 240 { "Latin" } else { "Latin text in selection" } }
        else if width < 240 { "拉丁文字" } else { "选区的拉丁文字校对语言" };
    raster::draw_text(c,x,y+42,caption,12,p.muted);
    let style_label = if en { "From style" } else { "跟随样式" };
    raster::fill_rounded_rect(c,right-102,y+35,86,26,5,p.panel_strong);
    if d.focus == STYLE_FOCUS { raster::stroke_rect(c,right-104,y+33,90,30,1,p.blue); }
    raster::draw_text(c,right-59-raster::measure_canvas_text(c,style_label,12)/2,y+40,style_label,12,
        if d.unsupported { p.muted } else { p.ink });
    raster::fill_rect(c,x,y+66,width,30,p.panel_strong);
    raster::stroke_rect(c,x,y+66,width,30,1,if d.focus == 0 { p.blue } else { p.line });
    let value = if d.text.len > 0 { d.text[..] } else if d.mixed { if en { "Mixed" } else { "多种语言" } }
        else if en { "From style" } else { "跟随样式" };
    let selected = d.focus == 0 && d.text.len > 0 && d.selected;
    let size = raster::measure_canvas_text(c,value,12);
    if selected { raster::fill_rect(c,x+6,y+71,min(width-34,size+4),20,p.blue); }
    let text_x = x+8;
    raster::draw_text_clipped(c,text_x-max(0,size-width+36),y+74,value,12,
        if selected { raster::hex(0xffffff) } else { p.ink },x+6,y+67,right-42,y+95);
    if d.focus == 0 && !d.selected && d.text.len > 0 {
        raster::fill_rect(c,text_x+min(size,width-36),y+73,1,16,p.ink);
    }
    for i in 4 {
        let row = if d.expanded { i } else { 3-i };
        raster::fill_rect(c,right-31-i,y+79+row,1+i*2,1,p.ink);
    }
    if d.expanded {
        let offset = min(d.offset,TAGS.len-box.rows);
        for i in box.rows {
            let row = y+100+i*24;
            if i+offset == d.index { raster::fill_rect(c,x,row,width,24,p.panel_strong); }
            raster::draw_text(c,x+8,row+5,TAGS[i+offset],12,if i+offset == d.index { p.blue } else { p.ink });
        }
    } else if d.unsupported || d.invalid {
        let label = if d.unsupported { if en { "Cannot edit this selection" } else { "此选区不支持语言设置" } }
            else if en { "Enter a language tag such as en-GB" } else { "请输入有效的语言标签，例如 en-GB" };
        raster::draw_text(c,x,y+105,label,12,p.ink);
    }
    for i in 2 {
        let left = right-102-96*i;
        let label = if i == 0 { if en { "Apply" } else { "应用" } } else if en { "Cancel" } else { "取消" };
        let color = if i == 0 && !d.unsupported { p.blue } else { p.panel_strong };
        raster::fill_rounded_rect(c,left,box.buttons,86,30,5,color);
        if d.focus == i+APPLY_FOCUS { raster::stroke_rect(c,left-2,box.buttons-2,90,34,1,p.blue); }
        raster::draw_text(c,left+43-raster::measure_canvas_text(c,label,12)/2,box.buttons+7,label,12,
            if i == 0 && !d.unsupported { raster::hex(0xffffff) } else { p.ink });
    }
}
