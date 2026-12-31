// Multi-tab PPTX Ribbon tools (Insert, Design Themes, SlideShow, View) & safe cascading box geometry.
namespace koffice_surface;
import std;
import kgpui;
import koffice_raster;

const SLIDE_TAB_HOME: i64 = 0;
const SLIDE_TAB_INSERT: i64 = 1;
const SLIDE_TAB_TRANSITIONS: i64 = 3;
const SLIDE_TAB_DESIGN: i64 = 2;
const SLIDE_TAB_SLIDESHOW: i64 = 5;
const SLIDE_TAB_VIEW: i64 = 7;

const SLIDE_TOOL_FADE: i64 = 40;
const SLIDE_TOOL_PUSH: i64 = 41;
const SLIDE_TOOL_AUTO: i64 = 42;
const SLIDE_TOOL_CLEAR: i64 = 43;
const SLIDE_TOOL_MASTER: i64 = 44;
const SLIDE_TOOL_ACCENT: i64 = 45;
const SLIDE_TOOL_PRESENTER: i64 = 46;
const SLIDE_TOOL_NEW_SLIDE: i64 = 1;
const SLIDE_TOOL_TEXTBOX: i64 = 2;
const SLIDE_TOOL_RECT: i64 = 3;
const SLIDE_TOOL_ROUNDRECT: i64 = 4;
const SLIDE_TOOL_ELLIPSE: i64 = 5;
const SLIDE_TOOL_ARROW: i64 = 6;
const SLIDE_TOOL_THEME_NAVY: i64 = 10;
const SLIDE_TOOL_THEME_WHITE: i64 = 11;
const SLIDE_TOOL_THEME_WARM: i64 = 12;
const SLIDE_TOOL_THEME_EMERALD: i64 = 13;
const SLIDE_TOOL_THEME_DARK: i64 = 14;
const SLIDE_TOOL_BG_PICKER: i64 = 15;
const SLIDE_TOOL_PLAY_START: i64 = 20;
const SLIDE_TOOL_PLAY_CUR: i64 = 21;
const SLIDE_TOOL_VIEW_NORMAL: i64 = 30;
const SLIDE_TOOL_VIEW_SORTER: i64 = 31;
const SLIDE_TOOL_VIEW_OUTLINE: i64 = 32;

// Provably safe cascading Y coordinate for newly inserted PPTX textboxes/shapes (never overlaps title/subtitle bands).
fn slide_new_box_y(existing_count: i64, stage_h: i64) -> i64
    requires valid: existing_count >= 0 && existing_count <= 256 && stage_h >= 200 && stage_h <= 4096
    ensures below_title: result >= (stage_h * 65) / 100
    ensures inside_stage: result < stage_h
{
    let base = (stage_h * 68) / 100;
    let row = (existing_count / 3) % 2;
    let candidate = base + row * 74;
    if candidate + 64 >= stage_h { return base; }
    return candidate;
}

fn slide_tab_tools(tab: i64) -> i64[8] {
    if tab == SLIDE_TAB_TRANSITIONS { return [SLIDE_TOOL_FADE, SLIDE_TOOL_PUSH, SLIDE_TOOL_AUTO, SLIDE_TOOL_CLEAR, 0, 0, 0, 0]; }
    if tab == SLIDE_TAB_INSERT { return [SLIDE_TOOL_NEW_SLIDE, SLIDE_TOOL_TEXTBOX, SLIDE_TOOL_RECT, SLIDE_TOOL_ROUNDRECT, SLIDE_TOOL_ELLIPSE, SLIDE_TOOL_ARROW, 0, 0]; }
    if tab == SLIDE_TAB_DESIGN { return [SLIDE_TOOL_THEME_NAVY, SLIDE_TOOL_THEME_WHITE, SLIDE_TOOL_THEME_WARM, SLIDE_TOOL_THEME_EMERALD, SLIDE_TOOL_THEME_DARK, SLIDE_TOOL_BG_PICKER, SLIDE_TOOL_MASTER, SLIDE_TOOL_ACCENT]; }
    if tab == SLIDE_TAB_SLIDESHOW { return [SLIDE_TOOL_PLAY_START, SLIDE_TOOL_PLAY_CUR, SLIDE_TOOL_PRESENTER, 0, 0, 0, 0, 0]; }
    if tab == SLIDE_TAB_VIEW { return [SLIDE_TOOL_VIEW_NORMAL, SLIDE_TOOL_VIEW_SORTER, SLIDE_TOOL_VIEW_OUTLINE, 0, 0, 0, 0, 0]; }
    return [0; 8];
}

fn slide_tab_tool_hit(tab: i64, w: i64, x: i64, y: i64) -> i64 {
    if tab <= 0 || y < 42 || y >= 104 || x < 10 || x >= w - 10 { return 0; }
    let span = 114;
    let idx = (x - 10) / span;
    if idx < 0 || idx >= 8 || 10 + idx * span + span - 6 > w - 8 || (x - 10) % span >= span - 6 { return 0; }
    let tools = slide_tab_tools(tab);
    return tools[idx];
}

fn draw_slide_tab_tools(c: raster::Canvas&, w: i64, p: kgpui_theme::Palette, english: bool, tab: i64) {
    let tools = slide_tab_tools(tab);
    let span = 114;
    for tool, i in tools {
        if tool == 0 { continue; }
        let left = 10 + i * span;
        if left + span - 6 > w - 8 { break; }
        let mid = left + (span - 6) / 2;
        raster::fill_rounded_rect(c, left, 42, span - 6, 62, 6, p.line);
        raster::fill_rounded_rect(c, left+1, 43, span - 8, 60, 5, p.panel_soft);
        if tool >= SLIDE_TOOL_FADE {
            let title: const u8[:] = if tool == SLIDE_TOOL_FADE { if english { "Fade" } else { "淡入淡出" } }
                else if tool == SLIDE_TOOL_PUSH { if english { "Push left" } else { "向左推进" } }
                else if tool == SLIDE_TOOL_AUTO { if english { "Fade · next 5s" } else { "淡入 · 5秒换页" } }
                else if tool == SLIDE_TOOL_CLEAR { if english { "Clear" } else { "取消切换" } }
                else if tool == SLIDE_TOOL_MASTER { if english { "Pale blue master" } else { "母版浅蓝底" } }
                else if tool == SLIDE_TOOL_PRESENTER { if english { "Presenter" } else { "演讲者视图" } }
                else { if english { "Blue accent" } else { "主题强调蓝" } };
            raster::button_text(c,left,42,span-6,62,title,11,p.ink);
            continue;
        }
        if tool >= SLIDE_TOOL_THEME_NAVY && tool <= SLIDE_TOOL_THEME_DARK {
            let sw_c: u32 = if tool == SLIDE_TOOL_THEME_NAVY { 0x0F172A }
                else if tool == SLIDE_TOOL_THEME_WHITE { 0xFFFFFF }
                else if tool == SLIDE_TOOL_THEME_WARM { 0xFFF7ED }
                else if tool == SLIDE_TOOL_THEME_EMERALD { 0x064E3B }
                else { 0x18181B };
            raster::fill_rounded_rect(c, mid - 22, 48, 44, 24, 4, raster::hex(sw_c));
            raster::stroke_rounded_rect(c, mid - 22, 48, 44, 24, 4, 1, p.line_strong);
        } else {
            let sym: const u8[:] = if tool == SLIDE_TOOL_NEW_SLIDE { "+页" }
                else if tool == SLIDE_TOOL_TEXTBOX { "A" }
                else if tool == SLIDE_TOOL_RECT { "▭" }
                else if tool == SLIDE_TOOL_ROUNDRECT { "▢" }
                else if tool == SLIDE_TOOL_ELLIPSE { "○" }
                else if tool == SLIDE_TOOL_ARROW { "→" }
                else if tool == SLIDE_TOOL_BG_PICKER { "BG" }
                else if tool == SLIDE_TOOL_PLAY_START { "▶" }
                else if tool == SLIDE_TOOL_PLAY_CUR { "▷" }
                else if tool == SLIDE_TOOL_VIEW_NORMAL { "▤" }
                else if tool == SLIDE_TOOL_VIEW_SORTER { "⊞" }
                else { "≡" };
            raster::button_text(c, left, 42, span-6, 34, sym, 14, p.accent);
        }
        let lbl: const u8[:] = if tool == SLIDE_TOOL_NEW_SLIDE { if english { "New Slide" } else { "新建幻灯片" } }
            else if tool == SLIDE_TOOL_TEXTBOX { if english { "Text Box" } else { "文本框" } }
            else if tool == SLIDE_TOOL_RECT { if english { "Rectangle" } else { "矩形" } }
            else if tool == SLIDE_TOOL_ROUNDRECT { if english { "Rounded" } else { "圆角矩形" } }
            else if tool == SLIDE_TOOL_ELLIPSE { if english { "Ellipse" } else { "椭圆" } }
            else if tool == SLIDE_TOOL_ARROW { if english { "Arrow" } else { "箭头" } }
            else if tool == SLIDE_TOOL_THEME_NAVY { if english { "Navy Pro" } else { "深蓝商务" } }
            else if tool == SLIDE_TOOL_THEME_WHITE { if english { "Clean White" } else { "极简白" } }
            else if tool == SLIDE_TOOL_THEME_WARM { if english { "Warm Amber" } else { "暖橙活力" } }
            else if tool == SLIDE_TOOL_THEME_EMERALD { if english { "Emerald" } else { "翡翠科技" } }
            else if tool == SLIDE_TOOL_THEME_DARK { if english { "Obsidian" } else { "极客暗黑" } }
            else if tool == SLIDE_TOOL_BG_PICKER { if english { "Bg Color" } else { "背景颜色" } }
            else if tool == SLIDE_TOOL_PLAY_START { if english { "From Start" } else { "从头放映" } }
            else if tool == SLIDE_TOOL_PLAY_CUR { if english { "From Current" } else { "当前页放映" } }
            else if tool == SLIDE_TOOL_VIEW_NORMAL { if english { "Normal" } else { "普通视图" } }
            else if tool == SLIDE_TOOL_VIEW_SORTER { if english { "Slide Sorter" } else { "浏览视图" } }
            else { if english { "Outline" } else { "大纲视图" } };
        raster::button_text(c, left, 76, span-6, 28, lbl, 11, p.ink);
    }
}
