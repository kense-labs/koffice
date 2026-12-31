// Shared tab geometry for native KGPUI and scripted events without a font canvas.
namespace koffice_surface;
import std;
import kgpui;
import koffice_raster;

const WORD_HOME: i64 = 0;
const WORD_INSERT: i64 = 1;
const WORD_LAYOUT: i64 = 2;
const WORD_REFERENCES: i64 = 3;
const WORD_REVIEW: i64 = 4;
const WORD_VIEW: i64 = 5;
const WORD_PREV_TAB: i64 = -2;
const WORD_NEXT_TAB: i64 = -3;

struct WordTabs {
    first: i64 = 0,
    limit: i64 = 0,
    end: i64 = 0,
    left: i64[6] = [-1;6],
    right: i64[6] = [-1;6],
}

fn word_tab_step(first: i64, limit: i64, forward: bool) -> i64
    requires valid: first >= 0 && first <= limit && limit <= 5
    ensures bounded: result >= 0 && result <= limit
    ensures next: !forward || first == limit || result == first+1
    ensures previous: forward || first == 0 || result == first-1
    ensures at_end: !forward || first != limit || result == first
    ensures at_start: forward || first != 0 || result == first
{
    if forward {
        if first == limit { return first; }
        return first+1;
    }
    if first == 0 { return first; }
    return first-1;
}

fn word_tabs(width: i64, english: bool, requested: i64) -> WordTabs {
    // Fixed 13px label advances plus padding. Never expose half a button.
    var spans: i64[6] = if english { [58,56,63,86,63,49] } else { [47;6] };
    if width >= 960 { spans[WORD_LAYOUT] = if english { 96 } else { 73 }; }
    var t = WordTabs { end: width-36, .. };
    var needed = 82;
    for span in spans { needed += span; }
    if needed > t.end {
        t.end -= 54;
        while t.limit < 5 && needed > t.end {
            needed -= spans[t.limit];
            t.limit++;
        }
    }
    t.first = clamp(requested,0,t.limit);
    var x = 82;
    for i in 6 {
        if i < t.first { continue; }
        if x+spans[i] > t.end { break; }
        t.left[i] = x;
        x += spans[i];
        t.right[i] = x;
    }
    return t;
}

fn word_tab_hit(t: WordTabs, x: i64, y: i64) -> i64 {
    if x < 0 || y < 3 || y >= 34 { return -1; }
    if t.limit > 0 && x >= t.end && x < t.end+54 {
        return if x < t.end+27 { WORD_PREV_TAB } else { WORD_NEXT_TAB };
    }
    for i in 6 {
        if x >= t.left[i] && x < t.right[i] { return i; }
    }
    return -1;
}

fn draw_word_tabs(c: raster::Canvas&, w: i64, en: bool, first: i64, active: i64, p: kgpui_theme::Palette) {
    let t = word_tabs(w,en,first);
    let zh: const u8[:][6] = ["开始","插入","布局","引用","审阅","视图"];
    let labels: const u8[:][6] = ["Home","Insert","Layout","References","Review","View"];
    for i in 6 {
        if t.left[i] < 0 { continue; }
        let label = if i == WORD_LAYOUT && w >= 960 {
            if en { "Page Layout" } else { "页面布局" }
        } else if en { labels[i] } else { zh[i] };
        raster::button_text(c,t.left[i],0,t.right[i]-t.left[i],36,label,13,if i == active { p.blue } else { p.body });
        if i == active {
            let lw = raster::measure_canvas_text(c, label, 13);
            raster::fill_rect(c, (t.left[i]+t.right[i]-lw)/2, 32, lw, 2, p.blue);
        }
    }
    if t.limit > 0 {
        raster::fill_rect(c,t.end,1,1,34,p.line);
        for i in 2 {
            let x = t.end+14+27*i;
            let d = if i == 0 { -1 } else { 1 };
            let enabled = if i == 0 { t.first > 0 } else { t.first < t.limit };
            let ink = if enabled { p.body } else { p.line };
            let dir = if i == 0 { raster::CHEVRON_LEFT } else { raster::CHEVRON_RIGHT };
            raster::draw_chevron(c, x as f64, 18.0, 3.8, dir, 1.3, ink);
        }
    }
}

const WORD_PARAGRAPH: i64 = 1;
const WORD_COMMENT: i64 = 2;
const WORD_FIT_WIDTH: i64 = 3;
const WORD_FIT_PAGE: i64 = 4;
const WORD_RULER: i64 = 5;
const WORD_PREVIOUS: i64 = 6;
const WORD_NEXT: i64 = 7;
const WORD_FIND: i64 = 8;
const WORD_COMMENTS: i64 = 9;
const WORD_LANGUAGE: i64 = 10;
const WORD_ZOOM_OUT: i64 = 11;
const WORD_ACTUAL: i64 = 12;
const WORD_ZOOM_IN: i64 = 13;
const WORD_INSERT_TABLE: i64 = 14;
const WORD_PAGE_BREAK: i64 = 15;
const WORD_ORIENTATION: i64 = 16;
const WORD_EYE_CARE: i64 = 17;
const WORD_OUTLINE_NAV: i64 = 18;
const WORD_ACCEPT: i64 = 19;
const WORD_REJECT: i64 = 20;

fn word_tools(tab: i64) -> i64[6] {
    if tab == WORD_INSERT { return [WORD_PARAGRAPH,WORD_COMMENT,WORD_INSERT_TABLE,WORD_PAGE_BREAK,0,0]; }
    if tab == WORD_LAYOUT { return [WORD_FIT_WIDTH,WORD_FIT_PAGE,WORD_RULER,WORD_ORIENTATION,0,0]; }
    if tab == WORD_REFERENCES { return [WORD_PREVIOUS,WORD_NEXT,WORD_FIND,0,0,0]; }
    if tab == WORD_REVIEW { return [WORD_COMMENTS,WORD_COMMENT,WORD_LANGUAGE,WORD_ACCEPT,WORD_REJECT,0]; }
    if tab == WORD_VIEW { return [WORD_ZOOM_OUT,WORD_ACTUAL,WORD_ZOOM_IN,WORD_EYE_CARE,WORD_OUTLINE_NAV,WORD_RULER]; }
    return [0;6];
}

fn word_tool_width(w: i64) -> i64
    requires viewport: w >= 320 && w <= 4096
    ensures inside: 16+3*result <= w
    ensures usable: result >= 100 && result <= 132
    ensures compact: w >= 412 || w-16-3*result < 3
{
    if w >= 412 { return 132; }
    return (w-16)/3;
}

fn word_tool_hit(tab: i64, width: i64, x: i64, y: i64) -> i64 {
    if y < 42 || y >= 104 || x < 8 || x >= width-8 { return 0; }
    let span = word_tool_width(clamp(width,320,4096));
    let cap = if width >= 860 { 6 } else if width >= 720 { 5 } else { 3 };
    let i = (x-8)/span;
    if i >= cap || (x-8)%span >= span-4 { return 0; }
    let tools = word_tools(tab);
    return tools[i];
}

fn draw_word_tools(c: raster::Canvas&, w: i64, en: bool, tab: i64, p: kgpui_theme::Palette,
                   enabled: bool[21], ruler: bool, comments: bool) {
    let zh: const u8[:][21] = ["","分段","新建批注","适合页宽","整页","标尺","上一标题","下一标题","查找","批注窗格","校对语言","缩小","实际大小","放大","插入表格","分页符","纸张方向","护眼模式","导航窗格","接受修订","拒绝修订"];
    let labels: const u8[:][21] = ["","Paragraph","Comment","Page width","One page","Ruler","Prev heading","Next heading","Find","Comments","Language","Zoom out","Actual size","Zoom in","Table","Page break","Orientation","Eye care","Outline","Accept change","Reject change"];
    let symbols: const u8[:][21] = ["","¶","+","↔","□","","↑","↓","","","Aa","−","100%","+","⊞","—","▭","◉","☰","✓","×"];
    let span = word_tool_width(clamp(w,320,4096));
    let cap = if w >= 860 { 6 } else if w >= 720 { 5 } else { 3 };
    let tools = word_tools(tab);
    for tool,i in tools {
        if tool == 0 || i >= cap { continue; }
        let left = 8+i*span;
        let mid = left+(span-4)/2;
        let is_en = enabled[tool];
        let on = (tool == WORD_RULER && ruler) || (tool == WORD_COMMENTS && comments);
        let ink = if !is_en { p.muted } else if on { p.blue } else { p.ink };
        let icon = if is_en { p.blue } else { p.muted };
        if on { raster::fill_rounded_rect(c,left,42,span-4,62,7,p.panel_soft); }
        if i > 0 { raster::fill_rect(c,left-3,49,1,47,p.line); }
        if tool == WORD_FIND {
            raster::draw_icon(c,raster::ICON_SEARCH,mid-8,51,16,icon);
        } else if tool == WORD_RULER {
            raster::stroke_rect(c,mid-13,53,27,12,1,icon);
            for k in 5 { raster::fill_rect(c,mid-10+5*k,54,1,if k%2 == 0 { 6 } else { 3 },icon); }
        } else if tool == WORD_COMMENTS || tool == WORD_COMMENT {
            raster::stroke_rect(c,mid-11,50,23,16,1,icon);
            raster::draw_line(c,mid-6,66,mid-6,70,icon);
            raster::draw_line(c,mid-6,70,mid,65,icon);
            raster::fill_rect(c,mid-5,58,11,1,icon);
            if tool == WORD_COMMENT { raster::fill_rect(c,mid,53,1,11,icon); }
            else { raster::fill_rect(c,mid-5,61,7,1,icon); }
        } else if tool == WORD_OUTLINE_NAV {
            raster::stroke_rect(c, mid - 10, 50, 20, 18, 1, icon);
            raster::fill_rect(c, mid - 6, 54, 12, 2, icon);
            raster::fill_rect(c, mid - 6, 59, 9, 2, icon);
            raster::fill_rect(c, mid - 6, 64, 11, 2, icon);
        } else if tool == WORD_EYE_CARE {
            raster::stroke_rect(c, mid - 10, 52, 20, 14, 1, icon);
            raster::fill_rounded_rect(c, mid - 4, 55, 8, 8, 4, icon);
        } else {
            let text = symbols[tool];
            raster::button_text(c,left,42,span-4,32,text,16,icon);
        }
        let label = if en { labels[tool] } else { zh[tool] };
        raster::button_text(c,left,74,span-4,30,label,12,ink);
    }
}
