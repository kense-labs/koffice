// Logical coordinates shared by worksheet toolbar drawing and pointer events.
namespace koffice_surface;
import std;
import kgpui;
import koffice_raster;
import koffice_ui;
import koffice_xlsx;
import .office_ribbon;

struct SheetRibbon {
    edges: i64[5],
    padding: i64,
    paste: i64,
    painter_width: i64,
    orientation_width: i64,
    merge_width: i64,
    viewport: i64,
    offset: i64,
    maximum: i64,
    backward: bool,
    forward: bool,
}

const SHEET_ACT_NONE: i64 = 0;
const SHEET_ACT_PASTE: i64 = 1;
const SHEET_ACT_CUT: i64 = 2;
const SHEET_ACT_COPY: i64 = 3;
const SHEET_ACT_FONT_INC: i64 = 10;
const SHEET_ACT_FONT_DEC: i64 = 11;
const SHEET_ACT_BOLD: i64 = 12;
const SHEET_ACT_ITALIC: i64 = 13;
const SHEET_ACT_UNDERLINE: i64 = 14;
const SHEET_ACT_STRIKE: i64 = 15;
const SHEET_ACT_FONT_COLOR: i64 = 16;
const SHEET_ACT_FILL_COLOR: i64 = 17;
const SHEET_ACT_BORDERS: i64 = 18;
const SHEET_ACT_WRAP: i64 = 20;
const SHEET_ACT_MERGE: i64 = 21;
const SHEET_ACT_FMT_CURRENCY: i64 = 30;
const SHEET_ACT_FMT_PERCENT: i64 = 31;
const SHEET_ACT_FMT_DEC_INC: i64 = 32;
const SHEET_ACT_FMT_DEC_DEC: i64 = 33;
const SHEET_ACT_AUTOSUM: i64 = 34;

// Non-Home XLSX Ribbon tabs & tool IDs
const SHEET_TAB_HOME: i64 = 0;
const SHEET_TAB_INSERT: i64 = 1;
const SHEET_TAB_LAYOUT: i64 = 2;
const SHEET_TAB_FORMULAS: i64 = 3;
const SHEET_TAB_DATA: i64 = 4;
const SHEET_TAB_REVIEW: i64 = 5;
const SHEET_TAB_VIEW: i64 = 6;

const SHEET_TOOL_INSERT_ROW: i64 = 40;
const SHEET_TOOL_INSERT_COL: i64 = 41;
const SHEET_TOOL_ADD_SHEET: i64 = 42;
const SHEET_TOOL_DEL_ROW: i64 = 43;
const SHEET_TOOL_DEL_COL: i64 = 44;
const SHEET_TOOL_SORT_ASC: i64 = 45;
const SHEET_TOOL_SORT_DESC: i64 = 46;
const SHEET_TOOL_AUTOFILTER: i64 = 47;
const SHEET_TOOL_FREEZE_ROW: i64 = 48;
const SHEET_TOOL_FREEZE_COL: i64 = 49;
const SHEET_TOOL_UNFREEZE: i64 = 50;
const SHEET_TOOL_CROSSHAIR: i64 = 51;
const SHEET_TOOL_RECALC: i64 = 52;
const SHEET_TOOL_FX_SUM: i64 = 53;
const SHEET_TOOL_FX_AVG: i64 = 54;
const SHEET_TOOL_FX_IF: i64 = 55;
const SHEET_TOOL_FX_COUNTIF: i64 = 56;
const SHEET_TOOL_FIND: i64 = 57;
const SHEET_TOOL_PIVOT: i64 = 58;

fn sheet_tab_tools(tab: i64) -> i64[6] {
    if tab == SHEET_TAB_INSERT { return [SHEET_TOOL_INSERT_ROW, SHEET_TOOL_INSERT_COL, SHEET_TOOL_ADD_SHEET, SHEET_TOOL_DEL_ROW, SHEET_TOOL_DEL_COL, 0]; }
    if tab == SHEET_TAB_LAYOUT { return [SHEET_TOOL_FREEZE_ROW, SHEET_TOOL_FREEZE_COL, SHEET_TOOL_UNFREEZE, 0, 0, 0]; }
    if tab == SHEET_TAB_FORMULAS { return [SHEET_TOOL_FX_SUM, SHEET_TOOL_FX_AVG, SHEET_TOOL_FX_IF, SHEET_TOOL_FX_COUNTIF, SHEET_TOOL_RECALC, 0]; }
    if tab == SHEET_TAB_DATA { return [SHEET_TOOL_SORT_ASC, SHEET_TOOL_SORT_DESC, SHEET_TOOL_AUTOFILTER, SHEET_TOOL_DEL_ROW, SHEET_TOOL_DEL_COL, SHEET_TOOL_PIVOT]; }
    if tab == SHEET_TAB_REVIEW { return [SHEET_TOOL_FIND, SHEET_TOOL_RECALC, 0, 0, 0, 0]; }
    if tab == SHEET_TAB_VIEW { return [SHEET_TOOL_FREEZE_ROW, SHEET_TOOL_FREEZE_COL, SHEET_TOOL_UNFREEZE, SHEET_TOOL_CROSSHAIR, 0, 0]; }
    return [0; 6];
}

fn sheet_tab_tool_hit(tab: i64, w: i64, x: i64, y: i64) -> i64 {
    if tab <= 0 || y < 42 || y >= 104 || x < 10 || x >= w - 10 { return 0; }
    let span = 112;
    let idx = (x - 10) / span;
    if idx < 0 || idx >= 6 || (x - 10) % span >= span - 6 { return 0; }
    let tools = sheet_tab_tools(tab);
    return tools[idx];
}

fn draw_sheet_tab_tools(c: raster::Canvas&, w: i64, p: kgpui_theme::Palette, english: bool, tab: i64, crosshair: bool) {
    let tools = sheet_tab_tools(tab);
    let span = 112;
    for tool, i in tools {
        if tool == 0 { continue; }
        let left = 10 + i * span;
        if left + span - 6 > w - 8 { break; }
        let on = tool == SHEET_TOOL_CROSSHAIR && crosshair;
        if on { raster::fill_rounded_rect(c, left, 42, span - 6, 62, 6, p.panel_strong); }
        else { raster::fill_rounded_rect(c, left, 42, span - 6, 62, 6, p.panel_soft); }
        raster::stroke_rounded_rect(c, left, 42, span - 6, 62, 6, 1, p.line);
        let sym: const u8[:] = if tool == SHEET_TOOL_INSERT_ROW { "+行" }
            else if tool == SHEET_TOOL_INSERT_COL { "+列" }
            else if tool == SHEET_TOOL_ADD_SHEET { "+表" }
            else if tool == SHEET_TOOL_DEL_ROW { "-行" }
            else if tool == SHEET_TOOL_DEL_COL { "-列" }
            else if tool == SHEET_TOOL_SORT_ASC { "A↓Z" }
            else if tool == SHEET_TOOL_SORT_DESC { "Z↓A" }
            else if tool == SHEET_TOOL_PIVOT { "Σ" }
            else if tool == SHEET_TOOL_AUTOFILTER { "▼" }
            else if tool == SHEET_TOOL_FREEZE_ROW { "⊞" }
            else if tool == SHEET_TOOL_FREEZE_COL { "⊟" }
            else if tool == SHEET_TOOL_UNFREEZE { "✕" }
            else if tool == SHEET_TOOL_CROSSHAIR { "╋" }
            else if tool == SHEET_TOOL_RECALC { "fx" }
            else if tool == SHEET_TOOL_FX_SUM { "Σ" }
            else if tool == SHEET_TOOL_FX_AVG { "x̄" }
            else if tool == SHEET_TOOL_FX_IF { "IF" }
            else if tool == SHEET_TOOL_FX_COUNTIF { "CNT" }
            else { "Q" };
        let lbl: const u8[:] = if tool == SHEET_TOOL_INSERT_ROW { if english { "Insert Row" } else { "插入行" } }
            else if tool == SHEET_TOOL_INSERT_COL { if english { "Insert Col" } else { "插入列" } }
            else if tool == SHEET_TOOL_ADD_SHEET { if english { "New Sheet" } else { "新建工作表" } }
            else if tool == SHEET_TOOL_DEL_ROW { if english { "Delete Row" } else { "删除行" } }
            else if tool == SHEET_TOOL_DEL_COL { if english { "Delete Col" } else { "删除列" } }
            else if tool == SHEET_TOOL_SORT_ASC { if english { "Sort A-Z" } else { "升序排序" } }
            else if tool == SHEET_TOOL_SORT_DESC { if english { "Sort Z-A" } else { "降序排序" } }
            else if tool == SHEET_TOOL_PIVOT { if english { "Group sum" } else { "分组求和" } }
            else if tool == SHEET_TOOL_AUTOFILTER { if english { "AutoFilter" } else { "自动筛选" } }
            else if tool == SHEET_TOOL_FREEZE_ROW { if english { "Freeze Row" } else { "冻结首行" } }
            else if tool == SHEET_TOOL_FREEZE_COL { if english { "Freeze Col" } else { "冻结首列" } }
            else if tool == SHEET_TOOL_UNFREEZE { if english { "Unfreeze" } else { "取消冻结" } }
            else if tool == SHEET_TOOL_CROSSHAIR { if english { "Crosshair" } else { "高亮行列" } }
            else if tool == SHEET_TOOL_RECALC { if english { "Recalculate" } else { "重算工作簿" } }
            else if tool == SHEET_TOOL_FX_SUM { if english { "SUM()" } else { "求和 SUM" } }
            else if tool == SHEET_TOOL_FX_AVG { if english { "AVERAGE()" } else { "平均 AVG" } }
            else if tool == SHEET_TOOL_FX_IF { if english { "IF()" } else { "条件 IF" } }
            else if tool == SHEET_TOOL_FX_COUNTIF { if english { "COUNTIF()" } else { "计数 COUNTIF" } }
            else { if english { "Find" } else { "查找" } };
        raster::button_text(c, left, 42, span-6, 34, sym, 14, p.accent);
        raster::button_text(c, left, 76, span-6, 28, lbl, 11, if on { p.accent } else { p.ink });
    }
}

fn sheet_ribbon_layout(c: const raster::Canvas&, w: i64, english: bool, scroll_left: i64) -> SheetRibbon {
    let compact = w <= 1120;
    let inset = if compact { 5 } else { 10 };
    let padding = inset - 1;
    let paste = inset + (if compact { 0 } else { 2 });
    let painter = clamp(raster::measure_canvas_text(c, if english { "Format Painter" } else { "格式刷" }, 10) + 14, 56, 90);
    let orientation = clamp(raster::measure_canvas_text(c, if english { "Orient" } else { "方向" }, 10) + 8, 30, 44);
    let merge = clamp(raster::measure_canvas_text(c, if english { "Merge" } else { "合并" }, 10) + 8, 36, 46);
    // Keep alignment_left == 799 at w == 1280 (edges[2] = 790) while fitting Number+AutoSum cleanly with 0 overflow.
    let font = paste + 69 + 2 + 58 * 2 + painter + inset;
    let alignment = if w >= 1200 { 790 } else { font + padding + 475 + inset };
    let number = alignment + padding + 6 * 32 + 20 + orientation + merge + 4;
    // Compact Number selector (58px) + Currency, %, .0, AutoSum Σ (4 * 25px = 100px).
    let end = number + padding + 58 + 4 * 25 + padding;
    let overflow = end > w - 2 && w > 2 * RIBBON_GUTTER;
    let viewport = if overflow { w - 2 * RIBBON_GUTTER } else { w };
    let maximum = if overflow { end + inset - viewport } else { 0 };
    let offset = clamp(scroll_left, 0, maximum);
    let back, more = ui_chrome::ribbon_overflow(viewport, end, offset);
    return SheetRibbon {
        edges: [inset,font,alignment,number,end], padding: padding, paste: paste, painter_width: painter,
        orientation_width: orientation, merge_width: merge, viewport: viewport, offset: offset, maximum: maximum,
        backward: overflow && back, forward: overflow && more,
    };
}

fn sheet_ribbon_action(g: SheetRibbon, w: i64, x: i64, y: i64) -> i64 {
    if y < 40 || y >= 92 { return SHEET_ACT_NONE; }
    let gutter = if g.maximum == 0 { 0 } else { RIBBON_GUTTER };
    if x < gutter || x >= gutter + g.viewport { return SHEET_ACT_NONE; }
    let origin = (w - g.viewport) / 2 - g.offset;
    let paste = origin + g.paste;
    if x >= paste && x < paste + 54 { return SHEET_ACT_PASTE; }
    if x >= paste + 72 && x < paste + 126 { return SHEET_ACT_CUT; }
    if x >= paste + 130 && x < paste + 184 { return SHEET_ACT_COPY; }
    let font = origin + g.edges[1] + g.padding;
    if y >= 50 && y < 84 {
        if x >= font + 180 && x < font + 210 { return SHEET_ACT_FONT_INC; }
        if x >= font + 212 && x < font + 242 { return SHEET_ACT_FONT_DEC; }
        if x >= font + 245 && x < font + 275 { return SHEET_ACT_BOLD; }
        if x >= font + 277 && x < font + 307 { return SHEET_ACT_ITALIC; }
        if x >= font + 309 && x < font + 339 { return SHEET_ACT_UNDERLINE; }
        if x >= font + 344 && x < font + 374 { return SHEET_ACT_STRIKE; }
        if x >= font + 374 && x < font + 404 { return SHEET_ACT_FONT_COLOR; }
        if x >= font + 404 && x < font + 434 { return SHEET_ACT_FILL_COLOR; }
        if x >= font + 434 && x < font + 464 { return SHEET_ACT_BORDERS; }
    }
    let align = alignment_left(g);
    if x >= align + 192 && x < align + 214 { return SHEET_ACT_WRAP; }
    let merge_x = align + 214 + g.orientation_width;
    if x >= merge_x && x < merge_x + g.merge_width { return SHEET_ACT_MERGE; }
    let number = origin + g.edges[3] + g.padding;
    let f0 = number + 60;
    if x >= f0 && x < f0 + 25 { return SHEET_ACT_FMT_CURRENCY; }
    if x >= f0 + 25 && x < f0 + 50 { return SHEET_ACT_FMT_PERCENT; }
    if x >= f0 + 50 && x < f0 + 75 { return SHEET_ACT_FMT_DEC_INC; }
    if x >= f0 + 75 && x < f0 + 102 { return SHEET_ACT_AUTOSUM; }
    return SHEET_ACT_NONE;
}

fn alignment_left(g: SheetRibbon) -> i64 {
    let gutter = if g.maximum == 0 { 0 } else { RIBBON_GUTTER };
    return gutter - g.offset + g.edges[2] + g.padding;
}

fn format_center(g: SheetRibbon) -> i64 {
    return alignment_left(g)-g.padding+(g.edges[3]-g.edges[2])/2;
}

fn format_trigger(g: SheetRibbon, x: i64, y: i64) -> bool {
    let inset = if g.maximum == 0 { 0 } else { RIBBON_GUTTER };
    let mid = format_center(g);
    return x >= inset && x < inset+g.viewport && x >= mid-39 && x < mid+39 && y >= 85 && y < 108;
}

fn sheet_alignment_hit(g: SheetRibbon, x: i64, y: i64) -> i64 {
    let gutter = if g.maximum == 0 { 0 } else { RIBBON_GUTTER };
    if y < 53 || y >= 83 || x < gutter || x >= gutter + g.viewport { return 0; }
    let dx = x - alignment_left(g);
    if dx < 0 || dx >= 6 * 32 || dx % 32 >= 30 { return 0; }
    return dx / 32 + 1;
}

fn sheet_ribbon_click(g: SheetRibbon, x: i64, y: i64) -> i64 {
    if y < RIBBON_TOP || y >= RIBBON_TOP + RIBBON_HEIGHT { return g.offset; }
    let inset = ui_chrome::RIBBON_SCROLL_INSET;
    // Step by groups, but never skip the rest of a group wider than the viewport.
    let step = max(1,g.viewport - inset * 2);
    let left = g.offset + inset;
    let right = g.offset + g.viewport - inset;
    if g.backward && x >= RIBBON_MARGIN && x < RIBBON_GUTTER {
        var target = 0;
        for i in 4 {
            if g.edges[i] < left - 2 { target = max(0,g.edges[i] - inset); }
        }
        return max(target,g.offset - step);
    }
    let next = RIBBON_GUTTER + g.viewport;
    if g.forward && x >= next && x < next + RIBBON_WIDTH {
        var target = g.maximum;
        for i in 4 {
            if g.edges[i] > left + 2 && g.edges[i + 1] > right + 2 {
                target = min(target,g.edges[i] - inset);
                break;
            }
        }
        return min(target,g.offset + step);
    }
    return g.offset;
}

fn draw_sheet_ribbon(c: raster::Canvas&, w: i64, p: kgpui_theme::Palette, english: bool, scroll_left: i64,
    selected: xlsx::GridAlignment = xlsx::GridAlignment { .. }, enabled: bool = true, format_focus: bool = false,
    cell_style: xlsx::GridCellStyle = xlsx::GridCellStyle { .. }) {
    let g = sheet_ribbon_layout(c,w,english,scroll_left);
    let origin = (w - g.viewport) / 2 - g.offset;
    let paste = origin + g.paste;
    ribbon_button(c,paste+26,raster::ICON_PASTE,if english { "Paste" } else { "粘贴" },p);
    ribbon_button(c,paste+99,raster::ICON_CUT,if english { "Cut" } else { "剪切" },p);
    ribbon_button(c,paste+157,raster::ICON_COPY,if english { "Copy" } else { "复制" },p);
    ribbon_button(c,paste+187+g.painter_width/2,raster::ICON_FORMAT_PAINTER,if english { "Format Painter" } else { "格式刷" },p);
    let font = origin + g.edges[1] + g.padding;
    ribbon_input(c,font,53,112,30,"Calibri",p);
    let sz_label = if cell_style.font_size_pt > 0 { str(cell_style.font_size_pt) } else { str("11") };
    ribbon_input(c,font+114,53,64,30,sz_label[..],p);
    ribbon_caption(c,font+195,58,"A⁺",13,p.muted);
    ribbon_caption(c,font+227,58,"A⁻",13,p.muted);
    let biu: bool[3] = [cell_style.bold, cell_style.italic, cell_style.underline];
    for i in 3 {
        if biu[i] { raster::fill_rounded_rect(c, font + 245 + i * 32, 53, 28, 28, 6, p.panel_strong); }
        raster::draw_icon(c,raster::ICON_BOLD+i,font+253+i*32,61,12,if biu[i] { p.accent } else { p.muted });
    }
    raster::draw_icon(c,raster::ICON_STRIKETHROUGH,font+354,61,12,p.muted);
    raster::draw_icon(c,raster::ICON_FONT_COLOR,font+384,61,12,p.muted);
    raster::draw_icon(c,raster::ICON_FILL_COLOR,font+412,61,12,p.muted);
    raster::draw_icon(c,raster::ICON_BORDERS,font+440,61,12,p.muted);
    let alignment = alignment_left(g);
    let horizontal = if selected.horizontal == 0 { 1 } else { selected.horizontal };
    let vertical = if selected.vertical == 0 { 2 } else { selected.vertical };
    for i in 6 {
        let active = enabled && (i+1 == horizontal || i-2 == vertical);
        let color = if active { p.accent } else if enabled { p.muted }
            else { raster::rgba(p.muted.r,p.muted.g,p.muted.b,102) };
        if active { raster::fill_rounded_rect(c,alignment+i*32,53,30,30,8,p.panel_strong); }
        let ax = alignment + 8 + i * 32;
        for j in 3 {
            let len = if i < 3 && j == 1 { 8 } else { 13 };
            let ay = if i < 3 { 62 + 5*j } else { 59 + 4*(i-3) + j*3 };
            raster::fill_rect(c,ax + (13-len)*i/2,ay,len,1,color);
        }
    }
    ribbon_caption(c,alignment+202,58,"↵",14,p.muted);
    ribbon_button(c,alignment+214+g.orientation_width/2,raster::ICON_TEXT_DIR,if english { "Orient" } else { "方向" },p);
    ribbon_button(c,alignment+214+g.orientation_width+g.merge_width/2,raster::ICON_MERGE_CENTER,if english { "Merge" } else { "合并" },p);
    let number = origin + g.edges[3] + g.padding;
    let nf = cell_style.num_fmt_id;
    let fmt_name = if nf == 9 || nf == 10 { if english { "Percent" } else { "百分比" } }
                   else if nf >= 1 && nf <= 4 { if english { "Number" } else { "数值" } }
                   else if (nf >= 14 && nf <= 17) || nf == 22 { if english { "Date" } else { "日期" } }
                   else if english { "General" } else { "常规" };
    ribbon_input(c,number,48,58,26,fmt_name,p);
    let formats: const u8[:][4] = ["¥","%",".0","Σ"];
    for i in 4 {
        let fx = number + 60 + i * 25;
        if i == 3 { raster::fill_rounded_rect(c, fx, 50, 23, 24, 4, p.panel_soft); }
        raster::button_text(c, fx, 50, 23, 24, formats[i], 12, if i == 3 { p.accent } else { p.muted });
    }
    let labels: const u8[:][4] = if english { ["Clipboard","Font","Alignment","Number"] } else { ["剪贴板","字体","对齐","数字"] };
    for i in 4 {
        if i < 3 { raster::fill_rect(c,origin+g.edges[i+1]-1,41,1,65,p.line); }
        ribbon_caption(c,origin+(g.edges[i]+g.edges[i+1])/2,95,labels[i],9,p.muted);
    }
    if enabled {
        let mid = format_center(g);
        raster::draw_chevron(c, (mid + 30) as f64, 95.5, 3.0, raster::CHEVRON_DOWN, 1.25, p.muted);
        if format_focus { raster::stroke_rounded_rect(c, mid - 39, 85, 78, 23, 6, 1, p.accent); }
    }
    if g.maximum == 0 { return; }
    raster::fill_rect(c,0,36,RIBBON_GUTTER,74,p.panel);
    raster::fill_rect(c,w-RIBBON_GUTTER,36,RIBBON_GUTTER,74,p.panel);
    ribbon_scroll_button(c,p,w,false,g.backward);
    ribbon_scroll_button(c,p,w,true,g.forward);
}
