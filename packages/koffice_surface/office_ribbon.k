// Shared geometry for the Office toolbar, status area and pointer targets.
namespace koffice_surface;
import std;
import koffice_raster;
import koffice_raster.shadow;
import koffice_i18n;
import kgpui;
import .word_tabs;

fn office_layout(w: i64, h: i64, collapsed: bool, surface: i64) -> kgpui_layout::ChromeLayout {
    var lo = kgpui_layout::compute_chrome(w, h, collapsed);
    let status = if surface == kgpui_theme::SURFACE_SPREADSHEET { 30 } else if surface == kgpui_theme::SURFACE_DOCUMENT && w <= 420 { 40 } else { 28 };
    lo.ribbon_panel.h = if collapsed { 0 } else { 75 };
    lo.workspace.y = lo.ribbon_tabs.h + lo.ribbon_panel.h;
    lo.status_bar.h = min(h, status);
    lo.status_bar.y = h - lo.status_bar.h;
    lo.workspace.h = max(0, lo.status_bar.y - lo.workspace.y);
    return lo;
}

fn ribbon_caption(c: raster::Canvas&, x: i64, y: i64, txt: const u8[:], size: i64, color: raster::Rgba) {
    let width = raster::measure_canvas_text(c, txt, size);
    raster::draw_text(c, x - width / 2, y, txt, size, color);
}

const BUTTON_DELETE: i64 = -2;
const BUTTON_CUT: i64 = -3;
const BUTTON_PASTE: i64 = -4;

fn ribbon_button(c: raster::Canvas&, x: i64, icon: i64, txt: const u8[:], p: kgpui_theme::Palette, enabled: bool = true) {
    let color = if enabled { p.muted } else if p.dark { raster::hex(0x50535E) } else { raster::hex(0xCDCDCD) };
    if icon > 0 { raster::draw_icon(c, icon, x - 7, 53, 14, color); }
    else if icon == 0 {
        raster::fill_rect(c, x, 54, 1, 13, color);
        raster::fill_rect(c, x - 6, 60, 13, 1, color);
    } else if icon == BUTTON_DELETE {
        raster::stroke_rect(c,x-3,52,7,4,1,color);
        raster::fill_rect(c,x-8,55,17,1,color);
        raster::stroke_rect(c,x-6,55,13,13,1,color);
        raster::fill_rect(c,x-2,58,1,7,color);
        raster::fill_rect(c,x+2,58,1,7,color);
    } else if icon == BUTTON_CUT {
        for i in 2 {
            let y = 52+10*i;
            raster::fill_rounded_rect(c,x-8,y,7,7,3,color);
            raster::fill_rounded_rect(c,x-7,y+1,5,5,2,p.panel);
        }
        raster::draw_line(c,x-3,57,x+7,67,color);
        raster::draw_line(c,x-3,63,x+7,53,color);
    } else if icon == BUTTON_PASTE {
        raster::stroke_rect(c,x-6,54,13,14,1,color);
        raster::fill_rect(c,x-3,52,7,5,p.panel);
        raster::stroke_rect(c,x-3,52,7,5,1,color);
        for i in 2 { raster::fill_rect(c,x-3,60+3*i,7,1,color); }
    } else {
        raster::stroke_rect(c,x-8,52,12,12,1,color);
        raster::fill_rect(c,x-4,56,12,12,p.panel);
        raster::stroke_rect(c,x-4,56,12,12,1,color);
    }
    ribbon_caption(c,x,73,txt,10,color);
}

fn ribbon_input(c: raster::Canvas&, x: i64, y: i64, w: i64, h: i64, txt: const u8[:], p: kgpui_theme::Palette) {
    raster::fill_rounded_rect(c, x, y, w, h, 8, p.panel_soft);
    raster::draw_text(c, x + 8, y + (h - 15) / 2, txt, 13, p.ink);
    raster::draw_line(c, x + w - 15, y + h / 2 - 2, x + w - 12, y + h / 2 + 1, p.muted);
    raster::draw_line(c, x + w - 12, y + h / 2 + 1, x + w - 9, y + h / 2 - 2, p.muted);
}

const STYLE_X: i64 = 853;
const STYLE_STEP: i64 = 66;

fn heading_event(ev: const kgpui_input::UiEvent&, collapsed: bool) -> i64 {
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN && !collapsed && ev.y >= 44 && ev.y < 92 &&
       ev.x >= STYLE_X && ev.x < STYLE_X+4*STYLE_STEP && (ev.x-STYLE_X)%STYLE_STEP < 64 {
        return (ev.x-STYLE_X)/STYLE_STEP;
    }
    if ev.kind != kgpui_input::EVT_KEY_DOWN { return -1; }
    let command = ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL);
    if command != kgpui_input::MOD_CMD && command != kgpui_input::MOD_CTRL { return -1; }
    let key = ev.key[..];
    if ev.mods == (command | kgpui_input::MOD_SHIFT) && (key == "n" || key == "N") { return 0; }
    if ev.mods == (command | kgpui_input::MOD_ALT) && key.len == 1 && key[0] >= '1' && key[0] <= '3' {
        return key[0] as i64 - 48;
    }
    return -1;
}

const RIBBON_MARGIN: i64 = 4;
const RIBBON_WIDTH: i64 = 27;
const RIBBON_TOP: i64 = 41;
const RIBBON_HEIGHT: i64 = 63;
const RIBBON_GUTTER: i64 = RIBBON_MARGIN + RIBBON_WIDTH;

// The panel has its own 94% alpha before the disabled control's group
// opacity is applied. Keep the intermediate premultiplied channels wide.
fn ribbon_button_channel(value: i64, opacity: i64) -> i64 {
    let alpha = 240 * opacity / 255;
    let source = (value * 240 + 127) / 255;
    return source * opacity / 255 + (value * (255 - alpha) + 127) / 255;
}

fn ribbon_border_channel(accent: i64, line: i64) -> i64 {
    return (accent * 18 + line * 82 + 50) / 100;
}

fn ribbon_scroll_button(c: raster::Canvas&, p: kgpui_theme::Palette, w: i64, forward: bool, enabled: bool) {
    let x = if forward { w - RIBBON_GUTTER } else { RIBBON_MARGIN };
    let y = RIBBON_TOP;
    let bw = RIBBON_WIDTH;
    let bh = RIBBON_HEIGHT;
    let color = p.accent;
    let line = p.line;
    let opacity = if enabled { 255 } else { 97 };
    let border = raster::rgba(ribbon_border_channel(color.r,line.r),ribbon_border_channel(color.g,line.g),
                              ribbon_border_channel(color.b,line.b),opacity);
    let panel = raster::rgb(ribbon_button_channel(p.panel.r,opacity),ribbon_button_channel(p.panel.g,opacity),
                            ribbon_button_channel(p.panel.b,opacity));
    raster::box_shadow_clipped(c,x,y,bw,bh,0,3,12,raster::rgba(20,27,43,(opacity + 5) / 10),0,36,w,110);
    raster::fill_rounded_rect(c,x,y,bw,bh,7,border);
    raster::fill_rounded_rect(c,x+1,y+1,bw-2,bh-2,6,panel);
    let accent = raster::rgba(color.r,color.g,color.b,opacity);
    let dir = if forward { 1 } else { -1 };
    let cx = x + bw / 2;
    let cy = y + bh / 2;
    raster::draw_line(c,cx - dir * 2,cy - 4,cx + dir * 2,cy,accent);
    raster::draw_line(c,cx + dir * 2,cy,cx - dir * 2,cy + 4,accent);
}

// The expanded Word panel spans 1204 px. Reserve both arrow gutters
// only when the panel overflows. Keep one style tile visible across pages.
fn word_ribbon_limit(width: i64) -> i64
    ensures bounded: result >= 0 && result <= 946
    ensures fits: (width >= 320 && width < 1204) || result == 0
    ensures reaches_end: width < 320 || width >= 1204 || result == 1266 - width
{
    if width < 320 || width >= 1204 { return 0; }
    return 1266 - width;
}

fn word_ribbon_page(width: i64, current: i64, forward: bool) -> i64
    requires narrow: width >= 320 && width < 1204
    requires visible: current >= 0 && current <= 1266-width
    ensures in_range: result >= 0 && result <= 1266-width
    ensures moves_right: !forward || current == 1266-width || result > current
    ensures moves_left: forward || current == 0 || result < current
    ensures overlap: result-current <= width-128 && current-result <= width-128
{
    let step = width-128;
    if forward {
        if current+step > 1266-width { return 1266-width; }
        return current+step;
    }
    if current < step { return 0; }
    return current-step;
}

fn word_ribbon_shift(width: i64, scroll: i64) -> i64 {
    let limit = word_ribbon_limit(width);
    return if limit == 0 { 0 } else { RIBBON_GUTTER - clamp(scroll,0,limit) };
}

// Compact clipboard icons free enough room for all four formatting
// targets before the right scroll gutter even at the 320 px minimum.
fn word_font_origin(width: i64) -> i64
    ensures compact: width < 320 || width > 700 || result == 132
    ensures accessible: width < 320 || width > 700 || result+31+117 <= width-31
    ensures full: (width >= 320 && width <= 700) || result == 203
{
    if width >= 320 && width <= 700 { return 132; }
    return 203;
}

fn file_menu_button_hit(w: i64, x: i64, y: i64) -> bool {
    return w >= 680 && x >= w - 116 && x < w - 64 && y >= 5 && y < 31;
}

fn qat_save_button_hit(w: i64, x: i64, y: i64) -> bool {
    return w >= 680 && x >= w - 60 && x < w - 34 && y >= 5 && y < 31;
}

// Clickable top Ribbon tab hit-test for Spreadsheet & Presentation surfaces.
fn surface_ribbon_tab_hit(c: const raster::Canvas&, surface: i64, w: i64, english: bool, x: i64, y: i64) -> i64 {
    if y < 2 || y >= 35 { return -1; }
    let slides = surface == kgpui_theme::SURFACE_PRESENTATION;
    let calc = surface == kgpui_theme::SURFACE_SPREADSHEET;
    if !slides && !calc { return -1; }
    let keys: const u8[:][12] = ["ribbon.home", "ribbon.insert", "ribbon.pageLayout", "ribbon.references", "ribbon.formulas", "ribbon.data", "ribbon.design", "ribbon.transitions", "ribbon.animations", "ribbon.slideshow", "ribbon.review", "ribbon.view"];
    let order: i64[8] = if slides { [0, 1, 6, 7, 8, 9, 10, 11] } else { [0, 1, 2, 4, 5, 10, 11, -1] };
    var tx = 91;
    let locale = if english { i18n::LOCALE_EN_US } else { i18n::LOCALE_ZH_CN };
    for idx, pos in order {
        if idx < 0 { break; }
        let label = i18n::msg(locale, keys[idx]);
        let lw = raster::measure_canvas_text(c, label, 13);
        if tx + lw >= w - 124 { break; }
        if x >= tx - 6 && x < tx + lw + 12 { return pos; }
        tx += lw + 21;
    }
    return -1;
}

fn draw_office_ribbon(c: raster::Canvas&, w: i64, surface: i64, theme: i64, collapsed: bool, english: bool,
                      enabled: bool[8] = [true; 8], heading: i64 = 0, scroll: i64 = 0,
                      word_tab: i64 = 0, word_first: i64 = 0, active_tab: i64 = 0) {
    let p = kgpui_theme::palette(theme, surface);
    let slides = surface == kgpui_theme::SURFACE_PRESENTATION;
    let calc = surface == kgpui_theme::SURFACE_SPREADSHEET;
    let accent = if slides || calc { p.accent } else { p.blue };
    let height = if collapsed { 36 } else { 111 };
    raster::fill_rect(c, 0, 0, w, height, p.panel);
    // Unified QAT Undo/Redo across DOCX, XLSX, and PPTX.
    raster::draw_icon(c, raster::ICON_UNDO, 12, 12, 12, p.muted);
    raster::draw_icon(c, raster::ICON_REDO, 39, 12, 12, p.muted);
    raster::fill_rect(c, 63, 1, 1, 34, p.line);
    if surface == kgpui_theme::SURFACE_DOCUMENT {
        draw_word_tabs(c,w,english,word_first,word_tab,p);
    } else {
        let keys: const u8[:][12] = ["ribbon.home", "ribbon.insert", "ribbon.pageLayout", "ribbon.references", "ribbon.formulas", "ribbon.data", "ribbon.design", "ribbon.transitions", "ribbon.animations", "ribbon.slideshow", "ribbon.review", "ribbon.view"];
        let order: i64[8] = if slides { [0, 1, 6, 7, 8, 9, 10, 11] } else if calc { [0, 1, 2, 4, 5, 10, 11, -1] } else { [0, 1, 2, 3, 10, 11, -1, -1] };
        var tx = 91;
        let locale = if english { i18n::LOCALE_EN_US } else { i18n::LOCALE_ZH_CN };
        for i, pos in order {
            if i < 0 { break; }
            let label = i18n::msg(locale, keys[i]);
            let lw = raster::measure_canvas_text(c, label, 13);
            if tx + lw >= w - 124 { break; }
            let is_act = pos == active_tab;
            raster::draw_text(c, tx, 10, label, 13, if is_act { accent } else { p.body });
            if is_act { raster::fill_rect(c, tx, 32, lw, 2, accent); }
            tx += lw + 21;
        }
    }
    if w >= 680 {
        let fl = if english { "File" } else { "文件" };
        raster::fill_rounded_rect(c, w - 116, 6, 52, 24, 5, accent);
        let flw = raster::measure_canvas_text(c, fl, 12);
        raster::draw_text(c, w - 116 + (52 - flw) / 2, 11, fl, 12, raster::rgb(255, 255, 255));
        raster::draw_icon(c, raster::ICON_SAVE, w - 54, 11, 14, p.muted);
    }
    let dy = if collapsed { -2 } else { 2 };
    raster::draw_line(c, w - 22, 18 + dy, w - 18, 18 - dy, p.muted);
    raster::draw_line(c, w - 18, 18 - dy, w - 14, 18 + dy, p.muted);
    raster::fill_rect(c, 0, height - 1, w, 1, p.line);
    if collapsed || word_tab != WORD_HOME || (slides && active_tab != 0) { return; }
    if slides {
        let labels: const u8[:][8] = if english { ["Undo","Redo","New slide","Duplicate","Delete","Copy","Cut","Paste"] }
            else { ["撤销","重做","新建幻灯片","复制幻灯片","删除幻灯片","复制","剪切","粘贴"] };
        let xs: i64[8] = [40,98,177,244,311,391,449,507];
        let icons: i64[8] = [raster::ICON_UNDO,raster::ICON_REDO,0,-1,BUTTON_DELETE,-1,BUTTON_CUT,BUTTON_PASTE];
        for i in 8 { ribbon_button(c, xs[i], icons[i], labels[i], p, enabled[i]); }
        raster::fill_rect(c, 135, 41, 1, 65, p.line);
        raster::fill_rect(c, 353, 41, 1, 65, p.line);
        ribbon_caption(c, 72, 95, if english { "Undo & Redo" } else { "撤销与恢复" }, 9, p.muted);
        ribbon_caption(c, 244, 95, if english { "Slides" } else { "幻灯片" }, 9, p.muted);
        ribbon_caption(c, 449, 95, if english { "Clipboard" } else { "剪贴板" }, 9, p.muted);
        if w >= 720 {
            raster::fill_rect(c, 542, 41, 1, 65, p.line);
            // Play Slideshow button
            raster::fill_rounded_rect(c, 554, 44, 52, 42, 6, p.panel_soft);
            raster::stroke_rect(c, 554, 44, 52, 42, 1, p.accent);
            raster::draw_line(c, 575, 53, 588, 60, p.accent);
            raster::draw_line(c, 588, 60, 575, 67, p.accent);
            raster::draw_line(c, 575, 53, 575, 67, p.accent);
            ribbon_caption(c, 580, 72, if english { "Play" } else { "放映" }, 10, p.accent);
            ribbon_caption(c, 580, 95, if english { "Show" } else { "演示" }, 9, p.muted);
        }
        if w >= 920 {
            raster::fill_rect(c, 616, 41, 1, 65, p.line);
            // Insert TextBox & Shape
            raster::fill_rounded_rect(c, 626, 46, 56, 38, 6, p.panel_soft);
            raster::stroke_rect(c, 646, 51, 16, 12, 1, p.body);
            raster::draw_text(c, 651, 52, "A", 10, p.body);
            ribbon_caption(c, 654, 70, if english { "Text Box" } else { "文本框" }, 9, p.body);
            raster::fill_rounded_rect(c, 688, 46, 56, 38, 6, p.panel_soft);
            raster::fill_rounded_rect(c, 708, 51, 16, 12, 3, p.accent);
            ribbon_caption(c, 716, 70, if english { "Shape" } else { "形状" }, 9, p.body);
            ribbon_caption(c, 685, 95, if english { "Insert" } else { "插入" }, 9, p.muted);
            raster::fill_rect(c, 754, 41, 1, 65, p.line);
            // Arrange Bring Front / Send Back
            raster::fill_rounded_rect(c, 764, 46, 54, 38, 6, p.panel_soft);
            raster::stroke_rect(c, 783, 53, 10, 8, 1, p.muted);
            raster::fill_rect(c, 788, 50, 10, 8, p.accent);
            ribbon_caption(c, 791, 70, if english { "Front" } else { "置顶" }, 9, p.body);
            raster::fill_rounded_rect(c, 824, 46, 54, 38, 6, p.panel_soft);
            raster::fill_rect(c, 843, 53, 10, 8, p.muted);
            raster::stroke_rect(c, 848, 50, 10, 8, 1, p.body);
            ribbon_caption(c, 851, 70, if english { "Back" } else { "置底" }, 9, p.body);
            ribbon_caption(c, 821, 95, if english { "Arrange" } else { "排列" }, 9, p.muted);
        }
        if w >= 1040 {
            raster::fill_rect(c, 888, 41, 1, 65, p.line);
            for i in 3 {
                let ax = 900 + i * 32;
                raster::fill_rounded_rect(c, ax, 52, 26, 24, 4, p.panel_soft);
                for j in 3 {
                    let len = if j == 1 { 8 } else { 14 };
                    raster::fill_rect(c, ax + 6 + (14 - len) * i / 2, 58 + j * 4, len, 1, p.body);
                }
            }
            ribbon_caption(c, 945, 95, if english { "Align" } else { "对齐" }, 9, p.muted);
        }
        if w >= 1180 {
            raster::fill_rect(c, 998, 41, 1, 65, p.line);
            // Format & Style group: Bold, Text Color (10x5), Shape Fill (10x5), Delete Shape
            raster::fill_rounded_rect(c, 1008, 48, 30, 30, 5, p.panel_soft);
            raster::draw_icon(c, raster::ICON_BOLD, 1017, 57, 12, p.body);
            raster::fill_rounded_rect(c, 1044, 48, 36, 30, 5, p.panel_soft);
            raster::draw_icon(c, raster::ICON_FONT_COLOR, 1056, 57, 12, p.accent);
            raster::fill_rounded_rect(c, 1086, 48, 36, 30, 5, p.panel_soft);
            raster::draw_icon(c, raster::ICON_FILL_COLOR, 1098, 57, 12, p.accent);
            raster::fill_rounded_rect(c, 1128, 48, 52, 30, 5, p.panel_soft);
            ribbon_caption(c, 1154, 57, if english { "Delete" } else { "删除" }, 11, p.red);
            ribbon_caption(c, 1094, 95, if english { "Format" } else { "样式" }, 9, p.muted);
        }
        return;
    }
    if calc { return; }
    let dx = word_ribbon_shift(w,scroll);
    let origin = word_font_origin(w);
    let compact = origin < 203;
    if compact {
        for i in 2 {
            let x = dx + 28 + i*38;
            let d = if i == 0 { -1 } else { 1 };
            let ink = if i == 0 { p.muted } else { p.line_strong };
            raster::stroke_rect(c,x-6,63,11,13,1,ink);
            raster::fill_rect(c,x-3,61,5,4,p.panel);
            raster::stroke_rect(c,x-3,61,5,4,1,ink);
            raster::fill_rect(c,x-4,67,9,6,p.panel);
            raster::draw_line(c,x-3*d,69,x+5*d,69,ink);
            raster::draw_line(c,x+2*d,66,x+5*d,69,ink);
            raster::draw_line(c,x+2*d,72,x+5*d,69,ink);
        }
        raster::draw_icon(c,raster::ICON_FORMAT_PAINTER,dx+97,62,14,p.muted);
    } else {
        ribbon_button(c, dx + 40, raster::ICON_PASTE, if english { "Paste" } else { "粘贴" }, p);
        ribbon_button(c, dx + 98, raster::ICON_COPY, if english { "Copy" } else { "复制" }, p);
        ribbon_button(c, dx + 156, raster::ICON_FORMAT_PAINTER, if english { "Painter" } else { "格式刷" }, p);
    }
    ribbon_input(c, dx + origin, 42, 126, 24, if english { "Calibri" } else { "宋体 / Calibri" }, p);
    ribbon_input(c, dx + origin+128, 42, 64, 24, "10.5", p);
    ribbon_input(c, dx + 738, 42, 96, 24, if english { "Line spacing" } else { "默认行距" }, p);
    let styles: const u8[:][4] = if english { ["Normal","Heading 1","Heading 2","Heading 3"] } else { ["正文","标题 1","标题 2","标题 3"] };
    let h_blue = if p.dark { raster::hex(0x6CB4EE) } else { raster::hex(0x2E74B5) };
    let h3_blue = if p.dark { raster::hex(0x5A9FD4) } else { raster::hex(0x1F4D78) };
    for i in 4 {
        let tx = dx + STYLE_X + i * STYLE_STEP;
        let is_act = (i == heading);
        raster::fill_rounded_rect(c, tx, 44, 64, 48, 7, if is_act { accent } else { p.line });
        raster::fill_rounded_rect(c, tx + 1, 45, 62, 46, 6, if is_act { p.panel_strong } else { p.panel_soft });
        let sz = if i == 1 { 14 } else if i == 2 { 12 } else { 11 };
        let clr = if i == 0 { p.ink } else if i == 3 { h3_blue } else { h_blue };
        let lw = raster::measure_canvas_text(c, styles[i], sz);
        let lx = tx + max(4, (64 - lw) / 2);
        let ly = 44 + (48 - sz) / 2 - 1;
        raster::draw_text_clipped(c, lx, ly, styles[i], sz, clr, tx + 2, 45, tx + 62, 90, i == 1 || i == 2, false);
    }
    raster::draw_icon(c, raster::ICON_SEARCH, dx + 1140, 61, 14, p.muted);
    ribbon_caption(c, dx + 982, 95, if english { "Styles" } else { "样式" }, 9, p.muted);
    ribbon_caption(c, dx + 1163, 95, if english { "Editing" } else { "编辑" }, 9, p.muted);
    raster::fill_rect(c, dx + 1122, 41, 1, 65, p.line);
    let fx = dx + origin + 7;
    let fy = 74;
    let cuts: i64[3] = if compact { [127,488,843] } else { [193,564,843] };
    for cut in cuts { raster::fill_rect(c, dx + cut, 41, 1, 65, p.line); }
    ribbon_caption(c, dx + (cuts[0] + 10) / 2, 95, if english { "Clipboard" } else { "剪贴板" }, 9, p.muted);
    ribbon_caption(c, dx + (cuts[0] + cuts[1]) / 2, 95, if english { "Font" } else { "字体" }, 9, p.muted);
    ribbon_caption(c, dx + (cuts[1] + cuts[2]) / 2, 95, if english { "Alignment" } else { "段落" }, 9, p.muted);
    for i in 3 { raster::draw_icon(c, raster::ICON_BOLD + i, fx + i * 28, fy, 12, p.muted); }
    raster::draw_icon(c, raster::ICON_STRIKETHROUGH, fx + 84, fy, 12, p.muted);
    raster::draw_icon(c, raster::ICON_FONT_COLOR, fx + 112, fy, 12, p.muted);
    raster::draw_text(c, fx + 140, fy - 1, "x₂", 12, p.muted);
    raster::draw_text(c, fx + 166, fy - 1, "x²", 12, p.muted);
    raster::draw_icon(c, raster::ICON_TEXT_HIGHLIGHT, fx + 194, fy, 12, p.muted);
    // Paragraph bullets & numbering icons above alignment row
    raster::draw_icon(c, raster::ICON_BULLETS, dx + cuts[1] + 16, 48, 12, p.muted);
    raster::draw_icon(c, raster::ICON_NUMBERING, dx + cuts[1] + 46, 48, 12, p.muted);
    for i in 4 {
        let ax = dx + cuts[1] + 16 + i * 30;
        for j in 3 {
            let len = if j == 1 && i < 3 { 8 } else { 13 };
            raster::fill_rect(c, ax + (13 - len) * i / 2, fy + j * 5, len, 1, p.muted);
        }
    }
    let limit = word_ribbon_limit(w);
    if limit > 0 {
        raster::fill_rect(c,0,36,RIBBON_GUTTER,74,p.panel);
        raster::fill_rect(c,w-RIBBON_GUTTER,36,RIBBON_GUTTER,74,p.panel);
        ribbon_scroll_button(c,p,w,false,scroll > 0);
        ribbon_scroll_button(c,p,w,true,scroll < limit);
    }
}

// Return the three pointer targets and slider width used by the status zoom
// controls.  Keeping this geometry in one place makes drawing and native
// pointer dispatch agree at narrow widths too.
fn zoom_geometry(w: i64, compact: bool) -> i64,i64,i64,i64 {
    let span = if compact { 52 } else { 80 };
    let left = max(0,w-38-span);
    return left-62,left,w-26,span;
}

const WORD_HOME_NONE: i64 = 0;
const WORD_HOME_PASTE: i64 = 1;
const WORD_HOME_COPY: i64 = 2;
const WORD_HOME_BOLD: i64 = 10;
const WORD_HOME_ITALIC: i64 = 11;
const WORD_HOME_UNDERLINE: i64 = 12;
const WORD_HOME_STRIKE: i64 = 13;
const WORD_HOME_COLOR: i64 = 14;
const WORD_HOME_HIGHLIGHT: i64 = 15;
const WORD_HOME_BULLETS: i64 = 20;
const WORD_HOME_NUMBERING: i64 = 21;
const WORD_HOME_ALIGN_LEFT: i64 = 22;
const WORD_HOME_ALIGN_CENTER: i64 = 23;
const WORD_HOME_ALIGN_RIGHT: i64 = 24;
const WORD_HOME_ALIGN_JUSTIFY: i64 = 25;

fn word_home_action(w: i64, scroll: i64, x: i64, y: i64) -> i64 {
    if y < 40 || y >= 96 { return WORD_HOME_NONE; }
    let dx = word_ribbon_shift(w, scroll);
    let origin = word_font_origin(w);
    let compact = origin < 203;
    let lx = x - dx;
    if !compact && y >= 42 && y < 90 {
        if lx >= 14 && lx < 68 { return WORD_HOME_PASTE; }
        if lx >= 72 && lx < 126 { return WORD_HOME_COPY; }
    }
    let fx = origin + 7;
    if y >= 68 && y < 92 {
        if lx >= fx - 6 && lx < fx + 20 { return WORD_HOME_BOLD; }
        if lx >= fx + 22 && lx < fx + 48 { return WORD_HOME_ITALIC; }
        if lx >= fx + 50 && lx < fx + 76 { return WORD_HOME_UNDERLINE; }
        if lx >= fx + 78 && lx < fx + 104 { return WORD_HOME_STRIKE; }
        if lx >= fx + 106 && lx < fx + 132 { return WORD_HOME_COLOR; }
        if lx >= fx + 188 && lx < fx + 214 { return WORD_HOME_HIGHLIGHT; }
    }
    let p_cut = if compact { 488 } else { 564 };
    if y >= 42 && y < 66 {
        if lx >= p_cut + 10 && lx < p_cut + 36 { return WORD_HOME_BULLETS; }
        if lx >= p_cut + 40 && lx < p_cut + 66 { return WORD_HOME_NUMBERING; }
    }
    if y >= 68 && y < 92 {
        for i in 4 {
            let ax = p_cut + 10 + i * 30;
            if lx >= ax && lx < ax + 24 { return WORD_HOME_ALIGN_LEFT + i; }
        }
    }
    return WORD_HOME_NONE;
}

const SLIDE_RIBBON_NONE: i64 = 0;
const SLIDE_RIBBON_PLAY: i64 = 1;
const SLIDE_RIBBON_TEXTBOX: i64 = 2;
const SLIDE_RIBBON_SHAPE: i64 = 3;
const SLIDE_RIBBON_FRONT: i64 = 4;
const SLIDE_RIBBON_BACK: i64 = 5;
const SLIDE_RIBBON_ALIGN_L: i64 = 6;
const SLIDE_RIBBON_ALIGN_C: i64 = 7;
const SLIDE_RIBBON_ALIGN_R: i64 = 8;
const SLIDE_RIBBON_BOLD: i64 = 9;
const SLIDE_RIBBON_TEXT_COLOR: i64 = 10;
const SLIDE_RIBBON_FILL_COLOR: i64 = 11;
const SLIDE_RIBBON_DEL_SHAPE: i64 = 12;

fn slide_ribbon_extra_hit(w: i64, x: i64, y: i64) -> i64 {
    if y < 44 || y >= 88 { return SLIDE_RIBBON_NONE; }
    if w >= 720 && x >= 554 && x < 606 { return SLIDE_RIBBON_PLAY; }
    if w >= 920 {
        if x >= 626 && x < 682 { return SLIDE_RIBBON_TEXTBOX; }
        if x >= 688 && x < 744 { return SLIDE_RIBBON_SHAPE; }
        if x >= 764 && x < 818 { return SLIDE_RIBBON_FRONT; }
        if x >= 824 && x < 878 { return SLIDE_RIBBON_BACK; }
    }
    if w >= 1040 && y >= 50 && y < 78 {
        for i in 3 {
            let ax = 900 + i * 32;
            if x >= ax && x < ax + 26 { return SLIDE_RIBBON_ALIGN_L + i; }
        }
    }
    if w >= 1180 && y >= 48 && y < 78 {
        if x >= 1008 && x < 1038 { return SLIDE_RIBBON_BOLD; }
        if x >= 1044 && x < 1080 { return SLIDE_RIBBON_TEXT_COLOR; }
        if x >= 1086 && x < 1122 { return SLIDE_RIBBON_FILL_COLOR; }
        if x >= 1128 && x < 1180 { return SLIDE_RIBBON_DEL_SHAPE; }
    }
    return SLIDE_RIBBON_NONE;
}

fn zoom_slider_pct(left: i64, span: i64, x: i64) -> i64
    requires valid: left >= 0 && left <= 8192 && span >= 20 && span <= 400 && x >= 0 && x <= 8192
    ensures bounded: result >= 10 && result <= 310
{
    if x <= left { return 10; }
    let right = left + span;
    if x >= right { return 310; }
    let rel = x - left;
    let raw = (rel * 300) / span;
    if raw <= 0 { return 10; }
    if raw >= 300 { return 310; }
    return 10 + raw;
}

fn zoom_slider_hit(w: i64, surface: i64, status_y: i64, x: i64, y: i64) -> i64 {
    let compact = w <= 420 || (surface == kgpui_theme::SURFACE_PRESENTATION && w <= 640);
    if y < status_y || w < 320 || w > 8192 { return -1; }
    let _, left, _, span = zoom_geometry(w, compact);
    if x < left - 4 || x > left + span + 4 { return -1; }
    return zoom_slider_pct(clamp(left, 0, 8192), clamp(span, 20, 400), clamp(x, 0, 8192));
}

// 0 means no hit, 1 is zoom out and 2 is zoom in.  The hit boxes are slightly
// wider than the glyphs so a real click remains usable on a touch-sized window.
fn zoom_hit(w: i64, surface: i64, status_y: i64, x: i64, y: i64) -> i64 {
    let compact = w <= 420 || (surface == kgpui_theme::SURFACE_PRESENTATION && w <= 640);
    if y < status_y || w < 320 { return 0; }
    let minus,_,plus,_ = zoom_geometry(w,compact);
    return zoom_button_at(minus,plus,x);
}

fn zoom_button_at(minus: i64, plus: i64, x: i64) -> i64
    requires targets: minus >= -62 && plus <= 9223372036854775795 && plus >= minus+24
    ensures known_action: result >= 0 && result <= 2
    ensures zoom_out: (result == 1) == (x >= minus-12 && x < minus+12)
    ensures zoom_in: (result == 2) == (x >= plus-12 && x < plus+12)
{
    if x >= minus-12 && x < minus+12 { return 1; }
    if x >= plus-12 && x < plus+12 { return 2; }
    return 0;
}

fn draw_status_zoom(c: raster::Canvas&, w: i64, y: i64, pct: i64, p: kgpui_theme::Palette, color: raster::Rgba,
                    compact: bool = false) {
    if w < 320 && !compact { return; }
    let minus,left,plus,span = zoom_geometry(w,compact);
    let s = str(pct,"%");
    raster::draw_text(c,minus,y+6,"−",13,p.muted);
    raster::draw_text(c,left-37,y+6,s[..],12,p.muted);
    raster::draw_text(c,plus,y+6,"+",13,p.muted);
    raster::fill_rounded_rect(c,left,y+14,span,3,1,p.line_strong);
    let bar = clamp((pct-10)*span/300,1,span);
    raster::fill_rect(c,left,y+14,bar,3,color);
    raster::fill_rounded_rect(c,left-6+bar,y+9,12,12,6,color);
    raster::fill_rounded_rect(c,left-4+bar,y+11,8,8,4,p.panel);
}
