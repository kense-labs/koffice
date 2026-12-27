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

fn sheet_ribbon_layout(c: const raster::Canvas&, w: i64, english: bool, scroll_left: i64) -> SheetRibbon {
    let compact = w <= 1120;
    let inset = if compact { 5 } else { 10 };
    let padding = inset - 1;
    let paste = inset + (if compact { 0 } else { 2 });
    let painter = clamp(raster::measure_canvas_text(c, if english { "Format Painter" } else { "格式刷" }, 10) + 14, 56, 90);
    let orientation = clamp(raster::measure_canvas_text(c, if english { "Text orientation" } else { "文字方向" }, 10) + 14, 56, 90);
    let merge = clamp(raster::measure_canvas_text(c, if english { "Merge & Center" } else { "合并居中" }, 10) + 14, 51, 90);
    // A split paste button, Cut, Copy, and Format Painter, with 2px gaps.
    let font = paste + 69 + 2 + 58 * 2 + painter + inset;
    let alignment = font + padding + 475 + inset;
    let number = alignment + padding + 7 * 32 + orientation + 2 + merge + 18 + inset;
    // The number-format selector and five 30px format controls with 2px gaps.
    let end = number + padding + 112 + 5 * 32 + padding;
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
    selected: xlsx::GridAlignment = xlsx::GridAlignment { .. }, enabled: bool = true, format_focus: bool = false) {
    let g = sheet_ribbon_layout(c,w,english,scroll_left);
    let origin = (w - g.viewport) / 2 - g.offset;
    let paste = origin + g.paste;
    ribbon_button(c,paste+26,raster::ICON_SAVE,if english { "Paste" } else { "粘贴" },p);
    ribbon_button(c,paste+99,raster::ICON_HIGHLIGHT,if english { "Cut" } else { "剪切" },p);
    ribbon_button(c,paste+157,-1,if english { "Copy" } else { "复制" },p);
    ribbon_button(c,paste+187+g.painter_width/2,raster::ICON_HIGHLIGHT,if english { "Format Painter" } else { "格式刷" },p);
    let font = origin + g.edges[1] + g.padding;
    ribbon_input(c,font,53,112,30,"Aptos",p);
    ribbon_input(c,font+114,53,64,30,"11",p);
    ribbon_caption(c,font+195,58,"A⁺",13,p.muted);
    ribbon_caption(c,font+227,58,"A⁻",13,p.muted);
    for i in 3 { raster::draw_icon(c,raster::ICON_BOLD+i,font+253+i*32,62,12,p.muted); }
    ribbon_caption(c,font+360,58,"S",13,p.muted);
    raster::fill_rect(c,font+354,66,12,1,p.muted);
    ribbon_caption(c,font+390,58,"A",13,p.muted);
    raster::draw_icon(c,raster::ICON_HIGHLIGHT,font+412,62,12,p.muted);
    raster::draw_icon(c,raster::ICON_TABLE,font+440,60,12,p.muted);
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
    ribbon_caption(c,alignment+207,58,"↵",14,p.muted);
    ribbon_button(c,alignment+224+g.orientation_width/2,raster::ICON_HIGHLIGHT,if english { "Text orientation" } else { "文字方向" },p);
    ribbon_button(c,alignment+226+g.orientation_width+g.merge_width/2,raster::ICON_TABLE,if english { "Merge & Center" } else { "合并居中" },p);
    let number = origin + g.edges[3] + g.padding;
    ribbon_input(c,number,42,112,30,if english { "General" } else { "常规" },p);
    let formats: const u8[:][5] = ["¥","%",".0←",".00→","⚙"];
    for i in 5 { ribbon_caption(c,number+129+i*32,59,formats[i],12,p.muted); }
    let labels: const u8[:][4] = if english { ["Clipboard","Font","Alignment","Number"] } else { ["剪贴板","字体","对齐","数字"] };
    for i in 4 {
        if i < 3 { raster::fill_rect(c,origin+g.edges[i+1]-1,41,1,65,p.line); }
        ribbon_caption(c,origin+(g.edges[i]+g.edges[i+1])/2,95,labels[i],9,p.muted);
    }
    if enabled {
        let mid = format_center(g);
        raster::draw_line(c,mid+27,94,mid+30,97,p.muted);
        raster::draw_line(c,mid+30,97,mid+33,94,p.muted);
        if format_focus { raster::stroke_rect(c,mid-39,85,78,23,1,p.accent); }
    }
    if g.maximum == 0 { return; }
    raster::fill_rect(c,0,36,RIBBON_GUTTER,74,p.panel);
    raster::fill_rect(c,w-RIBBON_GUTTER,36,RIBBON_GUTTER,74,p.panel);
    ribbon_scroll_button(c,p,w,false,g.backward);
    ribbon_scroll_button(c,p,w,true,g.forward);
}
