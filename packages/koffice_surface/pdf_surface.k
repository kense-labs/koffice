// PDF toolbar, scrollable thumbnail rail and page canvas.
namespace koffice_surface;
import std;
import math;
import koffice_raster;
import kgpui;
import koffice_pdf;
import .md_prompt;
import .office_ribbon;
import .scrollbar;

const PDF_RAIL_THUMBS: i64 = 0;
const PDF_RAIL_OUTLINES: i64 = 1;
const PDF_RAIL_ANNOTS: i64 = 2;
const PDF_TOOL_HAND: i64 = 6;
const PDF_STATUS_H: i64 = 28;
const PDF_VIEW_SINGLE: i64 = 0;
const PDF_VIEW_CONTINUOUS: i64 = 1;
const PDF_VIEW_TWO_PAGE: i64 = 2;

fn pdf_pan_clamp(val: i64, limit: i64) -> i64
    requires valid: limit >= 0 && limit <= 4096
    ensures bounded: result >= -limit && result <= limit
{
    if val < -limit { return -limit; }
    if val > limit { return limit; }
    return val;
}

// Provably bounded PDF thumbnail preview width from 0..100% zoom slider.
fn pdf_thumb_width(slider_pct: i64) -> i64
    requires valid: slider_pct >= 0 && slider_pct <= 100
    ensures bounded: result >= 72 && result <= 160
{
    return 72 + (slider_pct * 88) / 100;
}

fn pdf_file_button_hit(w: i64, x: i64, y: i64) -> bool {
    return w > 960 && x >= 8 && x < 60 && y >= 5 && y < 35;
}

fn pdf_eye_care_hit(w: i64, status_y: i64, x: i64, y: i64) -> bool {
    return w >= 720 && y >= status_y && x >= 362 && x < 436;
}

fn pdf_rail_close_hit(rail_w: i64, x: i64, y: i64) -> bool {
    return rail_w > 64 && x >= rail_w - 26 && x < rail_w - 4 && y >= 42 && y < 64;
}

fn pdf_thumb_slider_hit(rail_w: i64, height: i64, x: i64, y: i64) -> i64 {
    let sy = height - PDF_STATUS_H - 28;
    if rail_w <= 96 || y < sy || y >= height - PDF_STATUS_H || x < 44 || x >= rail_w - 8 { return -1; }
    let left = 60;
    let right = max(left + 20, rail_w - 24);
    if x <= left { return 0; }
    if x >= right { return 100; }
    return ((x - left) * 100) / (right - left);
}

fn pdf_view_mode_hit(w: i64, status_y: i64, x: i64, y: i64) -> i64 {
    if w < 640 || y < status_y || x < 214 || x >= 352 { return -1; }
    return (x - 214) / 46;
}

struct PdfSearch {
    focused: bool = false,
    query: u8[..128] = "",
    count: i64 = 0,
    current: i64 = 0,
    hit: pdf::PdfSearchHit = pdf::PdfSearchHit { .. },
}

struct PdfSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_thumbnails: bool = true,
    rail_tab: i64 = 0,
    view_mode: i64 = 0,
    pan_x: i64 = 0,
    pan_y: i64 = 0,
    english: bool = false,
    search: PdfSearch = PdfSearch { .. },
    editing: i64 = 0,
    anchor_byte: i64 = -1,
    caret_byte: i64 = -1,
    organizer: bool = false,
    confirm_delete: bool = false,
    undo: bool = false,
    redo: bool = false,
    readonly: bool = false,
    save_failed: bool = false,
    saved: bool = false,
    thumb_scale: i64 = 40,
    eye_care: bool = false,
    sel_active: bool = false,
    sel_x0: f64 = 0.0,
    sel_y0: f64 = 0.0,
    sel_x1: f64 = 0.0,
    sel_y1: f64 = 0.0,
}

fn pdf_search_rect(w: i64, search: PdfSearch) -> i64, i64, i64 {
    let x = if w > 960 { 560 } else { 501 };
    let sw = min(300,w-351-x-8);
    if w <= 480 { return 6,40,w-114; }
    if w >= 900 && sw >= 180 { return x,5,sw; }
    if search.focused || search.query.len > 0 { return w-310,40,300; }
    return if w >= 900 { x } else { w-161 },5,26;
}

fn pdf_search_bar(c: raster::Canvas&, spec: PdfSurfaceSpec) {
    let p = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PDF);
    let s = spec.search;
    let x,y,w = pdf_search_rect(spec.width,s);
    raster::fill_rounded_rect(c,x,y,w,30,8,p.panel_soft);
    raster::draw_icon(c,raster::ICON_SEARCH,x+6,y+7,14,p.muted);
    if w < 40 { return; }
    if s.focused { raster::stroke_rounded_rect(c,x,y,w,30,8,1,p.accent); }
    let label = if s.query.len > 0 { s.query[..] } else if spec.english { "Search" } else { "搜索" };
    let end = if s.query.len == 0 { x+w-45 } else { x+w-135 };
    raster::draw_text_clipped(c,x+24,y+6,label,13,p.body,x+20,y,end,y+30);
    if s.query.len > 0 {
        raster::draw_text_clipped(c,end,y+7,str(s.current," / ",s.count),12,p.body,end,y,x+w-72,y+30);
        raster::button_text(c,x+w-72,y,24,30,"×",14,p.body);
    }
    let ink = if s.count > 0 { p.ink } else { p.muted };
    // The bundled fonts lack U+2303 and U+2304. Center each anti-aliased chevron in its 24-point target.
    for i in 2 {
        let cx = x + w - 36 + 24 * i;
        let dy = if i == 0 { 2 } else { -2 };
        raster::draw_line(c, cx - 4, y + 15 + dy, cx, y + 15 - dy, ink);
        raster::draw_line(c, cx, y + 15 - dy, cx + 4, y + 15 + dy, ink);
    }
}

const PDF_ORG_PREV: i64 = 1;
const PDF_ORG_NEXT: i64 = 2;
const PDF_ORG_EARLIER: i64 = 3;
const PDF_ORG_LATER: i64 = 4;
const PDF_ORG_DELETE: i64 = 5;
const PDF_ORG_NAV: i64 = 6;
const PDF_ORG_CLOSE: i64 = 7;
const PDF_ORG_ROTATE: i64 = 8;
const PDF_ORG_INSERT: i64 = 9;
const PDF_ORG_EXTRACT: i64 = 10;
const PDF_ORG_SPLIT: i64 = 11;
const PDF_ORG_MERGE: i64 = 12;

// Tighten row spacing in short windows. Hit testing uses the same layout.
fn organizer_row(y: i64, height: i64) -> i64 {
    if height >= 289 { return y; }
    return 74 + (y-87)/41*33;
}

fn pdf_organizer_button(width: i64, action: i64) -> i64,i64,i64 {
    let x = (width-308)/2;
    if action >= PDF_ORG_EXTRACT { return x+12+96*(action-PDF_ORG_EXTRACT),251,92; }
    if action == PDF_ORG_INSERT { return x+12,210,284; }
    if action == PDF_ORG_PREV { return x+12,87,62; }
    if action == PDF_ORG_NEXT { return x+234,87,62; }
    if action == PDF_ORG_NAV { return x+12,169,92; }
    if action == PDF_ORG_ROTATE { return x+108,169,92; }
    if action == PDF_ORG_CLOSE { return x+204,169,92; }
    return x+12+96*(action-PDF_ORG_EARLIER),128,92;
}

fn pdf_organizer_hit(width: i64, x: i64, y: i64, height: i64 = 800) -> i64 {
    let left = (width-308)/2;
    if x < left || x >= left+308 || y < 44 || y >= organizer_row(251,height)+38 { return PDF_ORG_CLOSE; }
    for i in PDF_ORG_MERGE {
        let bx,row,bw = pdf_organizer_button(width,i+1);
        let by = organizer_row(row,height);
        if x >= bx && x < bx+bw && y >= by && y < by+28 { return i+1; }
    }
    return 0;
}

fn pdf_organizer_enabled(action: i64, doc: const pdf::PdfDocument&, confirm: bool) -> bool {
    let page = doc.active_page;
    let count = doc.pages.len;
    if action == PDF_ORG_CLOSE { return true; }
    if action == PDF_ORG_DELETE { return count > 1 && pdf::can_change_page_order(doc); }
    if confirm { return false; }
    if action == PDF_ORG_EARLIER || action == PDF_ORG_LATER {
        if !pdf::can_change_page_order(doc) { return false; }
        return if action == PDF_ORG_EARLIER { page > 0 } else { page+1 < count };
    }
    if action == PDF_ORG_PREV { return page > 0; }
    if action == PDF_ORG_NEXT { return page+1 < count; }
    if action == PDF_ORG_EXTRACT || action == PDF_ORG_MERGE { return doc.valid && doc.insert_allowed && count > 0; }
    if action == PDF_ORG_SPLIT { return doc.valid && doc.insert_allowed && page+1 < count; }
    if action == PDF_ORG_INSERT { return pdf::can_insert_blank_page(doc); }
    if action == PDF_ORG_ROTATE { return doc.insert_allowed; }
    return action == PDF_ORG_NAV;
}

fn pdf_organizer(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) {
    let p = kgpui_theme::palette(spec.theme_mode,kgpui_theme::SURFACE_PDF);
    let en = spec.english;
    let confirm = spec.confirm_delete;
    let x = (spec.width-308)/2;
    let h = min(spec.height,organizer_row(251,spec.height)+38)-44;
    raster::fill_rounded_rect(c,x,44,308,h,8,p.line_strong);
    raster::fill_rounded_rect(c,x+1,45,306,h-2,7,p.panel);
    let title = if confirm { if en { "Delete the selected page?" } else { "确定删除选中的页面？" } }
        else if en { "Organize PDF pages" } else { "整理 PDF 页面" };
    raster::draw_text(c,x+12,if spec.height < 289 { 49 } else { 55 },title,15,p.ink);
    let counter = str(doc.active_page+1," / ",doc.pages.len);
    raster::button_text(c,x+74,organizer_row(87,spec.height),160,28,counter[..],14,p.ink);
    let labels: const u8[:][12] = [
        if en { "Prev" } else { "上一页" }, if en { "Next" } else { "下一页" },
        if en { "Earlier" } else { "前移" }, if en { "Later" } else { "后移" },
        if confirm { if en { "Confirm" } else { "确认删除" } } else if en { "Delete" } else { "删除" },
        if en { "Thumbnails" } else { "切换缩略图" }, if en { "Cancel" } else { "取消" },
        if en { "Rotate right" } else { "向右旋转" },
        if en { "Insert blank page after selection" } else { "在所选页后插入空白页" },
        if en { "Extract page" } else { "提取当前页" },
        if en { "Split after" } else { "从此页后拆分" },
        if en { "Merge PDF…" } else { "合并 PDF…" }
    ];
    for i in PDF_ORG_MERGE {
        let bx,row,bw = pdf_organizer_button(spec.width,i+1);
        let by = organizer_row(row,spec.height);
        let enabled = pdf_organizer_enabled(i+1,doc,confirm);
        let ink = if !enabled { p.muted } else if i+1 == PDF_ORG_DELETE { p.red } else { p.ink };
        raster::fill_rounded_rect(c,bx,by,bw,28,6,if enabled { p.panel_strong } else { p.panel_soft });
        raster::button_text(c,bx,by,bw,28,labels[i],12,ink);
    }
}

// Feedback belongs to one revision and permission epoch. An in-flight
// retry must not present an earlier error or a superseded acknowledgement.
const PDF_SAVE_IDLE: i64 = 0;
const PDF_SAVE_OK: i64 = 1;
const PDF_SAVE_FAILED: i64 = 2;

fn pdf_save_feedback(revision: i64, saved_revision: i64, epoch: i64, saved_epoch: i64,
                     pending: bool, restricted: bool, failed: bool, dirty: bool) -> i64
    ensures bounded: result >= 0 && result <= 2
    ensures unavailable: (!pending && !restricted && saved_revision >= 0) || result == 0
    ensures current: result == 0 || (revision == saved_revision && epoch == saved_epoch)
    ensures clean: result != 1 || (!dirty && !failed)
    ensures rejected: result != 2 || failed
    ensures failure_visible: restricted || pending || saved_revision < 0 || revision != saved_revision || epoch != saved_epoch || !failed || result == 2
    ensures success_visible: restricted || pending || saved_revision < 0 || revision != saved_revision || epoch != saved_epoch || failed || dirty || result == 1
{
    if restricted || pending || saved_revision < 0 || revision != saved_revision || epoch != saved_epoch { return PDF_SAVE_IDLE; }
    if failed { return PDF_SAVE_FAILED; }
    if dirty { return PDF_SAVE_IDLE; }
    return PDF_SAVE_OK;
}

fn pdf_edit_tools(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) {
    let p = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PDF);
    let w = spec.width;
    if w > 960 {
        let fl = if spec.english { "File" } else { "文件" };
        let crimson = if p.dark { raster::hex(0xEF5350) } else { raster::hex(0xD93829) };
        raster::fill_rounded_rect(c, 8, 7, 52, 26, 6, crimson);
        raster::button_text(c, 8, 7, 52, 26, fl, 12, raster::rgb(255, 255, 255));
    }
    let save_x = if w > 960 || w <= 480 { 67 } else { 8 };
    raster::fill_rounded_rect(c,save_x,5,67,30,8,p.line_strong);
    raster::fill_rounded_rect(c,save_x+1,6,65,28,7,p.panel);
    if spec.save_failed || spec.saved {
        let message = if spec.save_failed { if spec.english { "Save failed" } else { "保存失败" } }
            else if spec.english { "Saved" } else { "已保存" };
        raster::button_text(c,save_x,5,67,30,message,11,if spec.save_failed { p.red } else { p.body });
    } else {
        // Ten visible icon pixels plus six pixels of spacing. The icon's
        // outline begins two pixels inside its 14 px square.
        let margin = raster::button_text(c,save_x,5,67,30,if spec.english { "Save" } else { "保存" },13,p.body,false,false,16);
        raster::draw_icon(c,raster::ICON_SAVE,save_x+margin-2,13,14,p.body);
    }
    if w <= 480 {
        raster::draw_icon(c, raster::ICON_HIGHLIGHT, 157, 13, 14, p.body);
        raster::fill_rounded_rect(c, 192, 6, 30, 30, 8, p.panel_strong);
        raster::fill_rect(c, 198, 16, 18, 9, raster::hex(0xFFF0BE));
        raster::button_text(c, 230, 5, 36, 30, "...", 14, p.body);
        return;
    }
    let delta = save_x - 67;
    let history = if spec.undo || doc.undo_ops.len > 0 { p.ink } else { p.muted };
    raster::draw_icon(c,raster::ICON_UNDO,157+delta,12,16,history);
    raster::draw_icon(c,raster::ICON_REDO,189+delta,12,16,if spec.redo { p.ink } else { p.muted });
    for i in 4 {
        raster::stroke_rect(c,230+delta+i%2*7,13+i/2*7,5,5,1,p.body);
    }
    let right = w-351;
    let long_bar = w >= 900;
    let cap = if long_bar { right-12 } else { w-161 };
    let icons: i64[6] = [0,raster::ICON_HIGHLIGHT,raster::ICON_UNDERLINE,0,0,0];
    for i in 6 {
        let x = 262 + i*32 + delta;
        if x+30 >= cap { break; }
        if i == doc.active_tool { raster::fill_rounded_rect(c,x,3,30,30,8,p.panel_strong); }
        if i == 0 {
            raster::draw_line(c,x+9,12,x+14,24,p.ink);
            raster::draw_line(c,x+9,12,x+21,17,p.ink);
            raster::draw_line(c,x+21,17,x+15,18,p.ink);
            raster::draw_line(c,x+15,18,x+14,24,p.ink);
        } else if i == 3 {
            raster::button_text(c,x,3,30,30,"S",14,p.body);
            raster::fill_rect(c,x+9,17,12,1,p.body);
        } else if i == 4 {
            raster::draw_line(c,x+8,24,x+20,11,p.body);
            raster::draw_line(c,x+11,24,x+22,13,p.body);
        } else if i == 5 {
            raster::button_text(c,x,3,30,30,"T",14,p.body);
        } else { raster::draw_icon(c,icons[i],x+8,11,14,p.body); }
    }
    if long_bar {
        for x in [142,217,257,555] { raster::fill_rect(c,x+delta,5,1,30,p.line); }
        raster::fill_rounded_rect(c,456+delta,3,30,30,7,p.panel_soft);
        raster::fill_rect(c,462+delta,13,17,9,raster::hex(0xFFF0BE));
        // Hand / Pan tool button (490+delta) & Quick Rotate 90° button (522+delta)
        let hc = if doc.active_tool == PDF_TOOL_HAND { p.accent } else { p.muted };
        if doc.active_tool == PDF_TOOL_HAND {
            raster::fill_rounded_rect(c, 490 + delta, 3, 28, 30, 7, p.panel_strong);
        }
        // Vector Hand icon (palm + 4 fingers)
        raster::fill_rounded_rect(c, 498 + delta, 16, 12, 9, 3, hc);
        for fi in 4 { raster::fill_rect(c, 498 + delta + fi * 3, 10 + (if fi == 0 || fi == 3 { 2 } else { 0 }), 2, 7, hc); }
        // Vector Rotate 90° icon (open square arc + arrowhead)
        let rx = 530 + delta;
        raster::fill_rect(c, rx + 2, 11, 10, 2, p.body);
        raster::fill_rect(c, rx + 2, 11, 2, 11, p.body);
        raster::fill_rect(c, rx + 2, 21, 11, 2, p.body);
        raster::fill_rect(c, rx + 11, 16, 2, 7, p.body);
        raster::draw_line(c, rx + 9, 8, rx + 13, 12, p.body);
        raster::draw_line(c, rx + 9, 15, rx + 13, 12, p.body);
    }
}

fn pdf_left_strip_hit(rail_w: i64, x: i64, y: i64) -> i64 {
    if rail_w <= 0 || x < 0 || x >= 36 { return -1; }
    if y >= 48 && y < 80 { return PDF_RAIL_THUMBS; }
    if y >= 86 && y < 118 { return PDF_RAIL_OUTLINES; }
    if y >= 124 && y < 156 { return PDF_RAIL_ANNOTS; }
    return -1;
}

fn pdf_outline_hit(rail_w: i64, height: i64, doc: const pdf::PdfDocument&, x: i64, y: i64) -> i64 {
    if rail_w <= 36 || x < 36 || x >= rail_w || y < 52 || y >= height - PDF_STATUS_H { return -1; }
    let idx = (y - 52) / 26;
    if idx < 0 || idx >= doc.outlines.len { return -1; }
    let target = doc.outlines[idx].page_index;
    return if target >= 0 && target < doc.pages.len { target } else { -1 };
}

fn pdf_annot_list_hit(rail_w: i64, height: i64, doc: const pdf::PdfDocument&, x: i64, y: i64) -> i64 {
    if rail_w <= 36 || x < 36 || x >= rail_w || y < 52 || y >= height - PDF_STATUS_H { return -1; }
    let idx = (y - 52) / 28;
    if idx < 0 || idx >= doc.annotations.len { return -1; }
    let target = doc.annotations[idx].page_index;
    return if target >= 0 && target < doc.pages.len { target } else { -1 };
}

// A boundary click is consumed, but cannot wrap around or change history.
fn pdf_step_page(current: i64, count: i64, forward: bool) -> i64
    requires valid_page: count > 0 && current >= 0 && current < count
    ensures in_range: result >= 0 && result < count
    ensures advance: !forward || current == count-1 || result == current+1
    ensures retreat: forward || current == 0 || result == current-1
    ensures stop_first: forward || current != 0 || result == 0
    ensures stop_last: !forward || current != count-1 || result == current
{
    if forward {
        if current == count-1 { return current; }
        return current+1;
    }
    if current == 0 { return 0; }
    return current-1;
}

fn pdf_page_buttons(width: i64) -> i64,i64,i64 {
    if width >= 900 { return width-351,width-249,30; }
    return width-132,width-26,24;
}

fn pdf_page_button_hit(width: i64, x: i64, y: i64, current: i64, count: i64) -> i64 {
    if width < 640 || y < 5 || y >= 35 || current < 0 || current >= count { return -1; }
    let back,next,size = pdf_page_buttons(width);
    if x >= back && x < back+size { return pdf_step_page(current,count,false); }
    if x >= next && x < next+size { return pdf_step_page(current,count,true); }
    return -1;
}

fn pdf_toolbar(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&, zoom: i64) {
    let p = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PDF);
    let w = spec.width;
    raster::fill_rect(c,0,0,w,39,p.panel);
    raster::fill_rect(c,0,39,w,1,p.line_strong);
    if !spec.readonly { pdf_edit_tools(c,spec,doc); }
    else if w < 640 {
        raster::button_text(c,8,5,36,30,"‹",15,p.body);
        raster::button_text(c,44,5,36,30,"›",15,p.body);
    }
    if w <= 480 {
        raster::fill_rect(c, 0, 39, w, 37, p.panel);
        pdf_search_bar(c,spec);
        raster::draw_text(c, w-70, 46, str(doc.active_page+1," / ",doc.pages.len), 13, p.body);
        raster::fill_rect(c, 0, 75, w, 1, p.line_strong);
        return;
    }
    if w >= 640 {
        let back,next,size = pdf_page_buttons(w);
        raster::button_text(c,back,5,size,30,"‹",15,p.muted);
        raster::button_text(c,next,5,size,30,"›",15,p.muted);
    }
    if w >= 900 {
        let right = w-351;
        raster::fill_rounded_rect(c,right+32,5,38,30,8,p.panel_soft);
        raster::button_text(c,right+32,5,38,30,str(doc.active_page+1),13,p.ink);
        raster::draw_text(c,right+73,10,str("/ ",doc.pages.len),13,p.muted);
        raster::fill_rect(c,right+138,5,1,30,p.line);
        raster::draw_text(c,right+155,10,str("−    ",zoom,"%    +"),13,p.body);
        raster::draw_text(c,w-95,10,"⁙",14,p.body);
        raster::fill_rounded_rect(c,w-70,5,30,30,8,p.panel_strong);
        raster::stroke_rect(c,w-60,13,10,14,1,p.ink);
        raster::stroke_rect(c,w-62,15,14,10,1,p.ink);
        raster::draw_text(c,w-31,9,"↔",15,p.body);
    } else if w >= 640 {
        let label = str(doc.active_page+1," / ",doc.pages.len);
        let info = str(label[..],"  ",zoom,"%");
        let text = if raster::measure_canvas_text(c,info[..],12) <= 80 { info[..] } else { label[..] };
        let left = w-67-raster::measure_canvas_text(c,text,12)/2;
        raster::draw_text_clipped(c,left,11,text,12,p.body,w-108,5,w-26,35);
    } else {
        raster::draw_text(c,w-132,10,str(doc.active_page+1," / ",doc.pages.len,"     ",zoom,"%"),13,p.body);
    }
    pdf_search_bar(c,spec);
}

struct PdfRail {
    width: i64 = 0,
    inset: i64 = 0,
    card_w: i64 = 0,
    card_h: i64 = 0,
    preview_w: i64 = 0,
    preview_h: i64 = 0,
    bottom: i64 = 0,
    first: i64 = 0,
    count: i64 = 0,
}

const PDF_RAIL_TOP: i64 = 72;
const PDF_RAIL_GAP: i64 = 12;

// The thumbnail grid uses a fixed 3:4 preview. Page rotation and document
// zoom change its contents, never the positions of the navigation buttons.
fn pdf_rail(spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) -> PdfRail {
    if !spec.show_thumbnails || !doc.nav_open || spec.width <= 640 { return PdfRail { .. }; }
    let tw = pdf_thumb_width(clamp(spec.thumb_scale, 0, 100));
    let width = clamp(tw + 74, 152, if spec.width <= 1120 { 192 } else { 244 });
    let inset = 8;
    let card_w = max(72, width - 48);
    let preview_w = max(56, min(tw, card_w - 22));
    let preview_h = (preview_w * 4 + 1) / 3;
    let card_h = preview_h + 18;
    let step = card_h + PDF_RAIL_GAP;
    let bottom = max(PDF_RAIL_TOP, spec.height - PDF_STATUS_H - 28);
    let space = max(0, bottom - PDF_RAIL_TOP);
    let visible = max(1, (space + PDF_RAIL_GAP) / step);
    let first = max(0, doc.active_page + 1 - visible);
    let count = min(doc.pages.len - first, (space + step - 1) / step);
    return PdfRail { width: width, inset: inset, card_w: card_w, card_h: card_h, first: first, count: count,
                     preview_w: preview_w, preview_h: preview_h, bottom: bottom };
}

fn pdf_thumbnail_hit(rail: PdfRail, x: i64, y: i64) -> i64 {
    if x < 36 || x >= rail.width - 10 || y < PDF_RAIL_TOP || y >= rail.bottom { return -1; }
    let step = rail.card_h + PDF_RAIL_GAP;
    let offset = y - PDF_RAIL_TOP;
    if offset / step >= rail.count || offset % step >= rail.card_h { return -1; }
    return rail.first + offset / step;
}

fn pdf_layout(spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) -> i64, f64, i64, i64, i64, i64 {
    let rail = pdf_rail(spec,doc).width;
    let page = doc.pages[doc.active_page];
    let rot = page.rotation_deg;
    let sideways = rot == 90 || rot == 270;
    let available_w = spec.width - rail;
    let w = if sideways { page.height_pt } else { page.width_pt };
    let h = if sideways { page.width_pt } else { page.height_pt };
    let fit_x = (available_w - 20) / (w as f64);
    let bar_h = if spec.width <= 480 { 76 } else { 40 };
    let fit_y = max(1, spec.height - bar_h - 20) / (h as f64);
    let fit = if doc.fit_mode == pdf::FIT_ACTUAL { 1.0 }
        else if doc.fit_mode == pdf::FIT_WIDTH { fit_x } else { min(fit_x,fit_y) };
    let scale = fit * doc.zoom_pct / 100.0;
    let pw = max(1,trunc(page.width_pt*scale+0.5) as i64);
    let ph = max(1,trunc(page.height_pt*scale+0.5) as i64);
    let dw = if sideways { ph } else { pw };
    let left = rail + max(0,(available_w-dw)/2);
    // Vertical centering follows the aspect ratio of the rounded CSS width.
    let top = if fit_y <= fit_x && doc.fit_mode == pdf::FIT_PAGE && doc.zoom_pct == 100 {
        trunc((spec.height + bar_h - (dw * h) / (w as f64)) / 2.0) as i64
    } else { bar_h + 10 };
    return rail,scale,pw,ph,left,top;
}

fn pdf_point(spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&, x: i64, y: i64) -> f64,f64 {
    let _,_,pw,ph,left,top = pdf_layout(spec,doc);
    let r = doc.pages[doc.active_page].rotation_deg;
    let dx = x-left;
    let dy = y-top;
    let u = if r == 90 { dy } else if r == 180 { pw-1-dx } else if r == 270 { pw-1-dy } else { dx };
    let v = if r == 90 { ph-1-dx } else if r == 180 { ph-1-dy } else if r == 270 { dx } else { dy };
    return (u as f64)/pw,(v as f64)/ph;
}

// Render in PDF page space first. One quarter-turn transform applied to the
// completed page keeps text, linework, annotations and evidence aligned.
fn paint_pdf_page(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&,
                  index: i64, commands: const pdf::PdfDrawCmd[:], scale: f64, pw: i64, ph: i64,
                  pal: kgpui_theme::Palette, thumbnail: bool) -> bool {
    let page = doc.pages[index];
    let px = 0;
    let py = 0;
    let paper = if spec.eye_care && !pal.dark { raster::hex(0xC7EDCC) } else { pal.page_sheet };
    if !raster::init(c,pw,ph,paper) { return false; }
    let page_h_pt = page.height_pt as f64;
    let sx = scale;
    let sy = scale;
    for cmd in commands {
        if cmd.page_index != index { continue; }
        let cr = ((cmd.color_rgb >> 16) & 0xFF) as! u8;
        let cg = ((cmd.color_rgb >> 8) & 0xFF) as! u8;
        let cb = (cmd.color_rgb & 0xFF) as! u8;
        let col = raster::rgb(cr, cg, cb);
        if cmd.kind == pdf::DRAW_FILL_RECT {
            let rx = px + trunc((cmd.x - page.left) * sx) as i64;
            let ry = py + trunc((page_h_pt + page.bottom - (cmd.y + cmd.h)) * sy) as i64;
            let rw = max(1, trunc(cmd.w * sx) as i64);
            let rh = max(1, trunc(cmd.h * sy) as i64);
            if rx >= px && ry >= py && rx + rw <= px + pw && ry + rh <= py + ph {
                raster::fill_rect(c, rx, ry, rw, rh, col);
            }
        } else if cmd.kind == pdf::DRAW_STROKE_RECT {
            let rx = px + trunc((cmd.x - page.left) * sx) as i64;
            let ry = py + trunc((page_h_pt + page.bottom - (cmd.y + cmd.h)) * sy) as i64;
            let rw = max(1, trunc(cmd.w * sx) as i64);
            let rh = max(1, trunc(cmd.h * sy) as i64);
            let sw = max(1, trunc(cmd.stroke_pt * sx) as i64);
            if rx >= px && ry >= py && rx + rw <= px + pw && ry + rh <= py + ph {
                raster::stroke_rect(c, rx, ry, rw, rh, sw, col);
            }
        } else if cmd.kind == pdf::DRAW_LINE {
            let x0 = px + trunc((cmd.x - page.left) * sx) as i64;
            let y0 = py + trunc((page_h_pt + page.bottom - cmd.y) * sy) as i64;
            let x1 = px + trunc((cmd.w - page.left) * sx) as i64;
            let y1 = py + trunc((page_h_pt + page.bottom - cmd.h) * sy) as i64;
            let sw_f = cmd.stroke_pt * sx;
            let sw = max(1, trunc(sw_f) as i64);
            let lx = min(x0, x1); let ly = min(y0, y1);
            let lw = max(sw, abs(x1 - x0)); let lh = max(sw, abs(y1 - y0));
            if lx >= px && ly >= py && lx + lw <= px + pw && ly + lh <= py + ph {
                if sw_f > 1.35 {
                    var lp = raster::Path2D { .. };
                    raster::path_move_to(lp, x0 as f64, y0 as f64);
                    raster::path_line_to(lp, x1 as f64, y1 as f64);
                    raster::stroke_path_styled(c, lp, min(sw_f, 16.0), col, raster::CAP_ROUND, raster::JOIN_ROUND, 0.0, 0.0);
                } else {
                    raster::draw_line(c, x0, y0, x1, y1, col);
                }
            }
        } else if cmd.kind == pdf::DRAW_TEXT && cmd.text_len > 0 {
            let tx = px + trunc((cmd.x - page.left) * sx) as i64;
            let ty = py + trunc((page_h_pt + page.bottom - cmd.y - cmd.font_pt) * sy) as i64;
            let fpx = max(if thumbnail { 6 } else { 9 }, min(32, trunc(cmd.font_pt * sy) as i64));
            let txt = doc.cmd_text_pool[cmd.text_off..cmd.text_off + cmd.text_len];
            // Highlight all search matches on the page (soft amber) and active match (orange).
            if !thumbnail && spec.search.query.len > 0 {
                let q = spec.search.query[..];
                var moff = 0;
                while moff + q.len <= txt.len {
                    let rel = find(txt[moff..], q);
                    if rel < 0 { break; }
                    let ma = moff + rel;
                    let mb = ma + q.len;
                    let hx = tx + raster::measure_canvas_text(c, txt[..ma], fpx);
                    let hlen = max(4, raster::measure_canvas_text(c, txt[ma..mb], fpx));
                    raster::fill_rounded_rect(c, hx, ty, hlen, fpx + 2, 2, raster::hex(0xFDE68A));
                    moff = mb;
                }
            }
            let hit = spec.search.hit;
            if !thumbnail && spec.search.current > 0 && hit.page_index == index {
                let start = page.text_off + hit.offset - cmd.search_off;
                let a = max(0,start);
                let b = min(txt.len,start+hit.length);
                if b > a {
                    let x = tx + raster::measure_canvas_text(c,txt[..a],fpx);
                    let len = raster::measure_canvas_text(c,txt[a..b],fpx);
                    raster::fill_rounded_rect(c, x, ty, max(4, len), fpx + 2, 2, raster::hex(0xFB923C));
                }
            }
            if cmd.bold {
                raster::draw_text_clipped(c, tx + 1, ty, txt, fpx, col, px + 4, py + 4, px + pw - 4, py + ph - 4);
            }
            raster::draw_text_clipped(c, tx, ty, txt, fpx, col, px + 4, py + 4, px + pw - 4, py + ph - 4);
        } else if cmd.kind == pdf::DRAW_IMAGE && cmd.image_index >= 0 && cmd.image_index < doc.images.len {
            let entry = doc.images[cmd.image_index];
            let raw = doc.image_pool[entry.data_off..entry.data_off + entry.data_len];
            var decoded = raster::Image { .. };
            let ok_img = if entry.is_jpeg { raster::decode_jpeg(raw, decoded) }
                         else { raster::decode_raw_pixels(raw, entry.width, entry.height, entry.comps, decoded) };
            let rx = px + trunc((cmd.x - page.left) * sx) as i64;
            let ry = py + trunc((page_h_pt + page.bottom - (cmd.y + cmd.h)) * sy) as i64;
            let rw = max(1, trunc(cmd.w * sx) as i64);
            let rh = max(1, trunc(cmd.h * sy) as i64);
            if ok_img {
                let _ = raster::blit_image_scaled(c, decoded, rx, ry, rw, rh);
            } else {
                raster::fill_rect(c, rx, ry, rw, rh, raster::hex(0xE2E8F0));
                raster::stroke_rect(c, rx, ry, rw, rh, 1, raster::hex(0x94A3B8));
            }
        }
    }

    // Render AcroForm /Subtype /Widget fields & subtle /Subtype /Link hints
    for wd in doc.widgets {
        if wd.page_index != index { continue; }
        let wx = px + trunc(wd.x * pw) as i64;
        let wy = py + trunc(wd.y * ph) as i64;
        let ww = max(12, trunc(wd.w * pw) as i64);
        let wh = max(12, trunc(wd.h * ph) as i64);
        if wx + ww <= px + pw && wy + wh <= py + ph {
            raster::fill_rounded_rect(c, wx, wy, ww, wh, 3, raster::hex(0xEFF6FF));
            raster::stroke_rounded_rect(c, wx, wy, ww, wh, 3, 1, raster::hex(0x3B82F6));
            if wd.is_checkbox {
                if wd.checked {
                    var cb = raster::Path2D { .. };
                    raster::path_move_to(cb, (wx as f64) + 3.0, (wy as f64) + (wh as f64) * 0.52);
                    raster::path_line_to(cb, (wx as f64) + (ww as f64) * 0.44, (wy as f64) + (wh as f64) - 3.0);
                    raster::path_line_to(cb, (wx as f64) + (ww as f64) - 3.0, (wy as f64) + 3.0);
                    raster::stroke_path_styled(c, cb, 1.6, raster::hex(0x1D4ED8), raster::CAP_ROUND, raster::JOIN_ROUND, 0.0, 0.0);
                }
            } else if wd.value.len > 0 {
                raster::draw_text_clipped(c, wx + 4, wy + max(1, (wh - 12) / 2), wd.value[..], 11, raster::hex(0x0F172A), wx + 2, wy, wx + ww - 2, wy + wh);
            }
        }
    }
    for lnk in doc.links {
        if lnk.page_index != index { continue; }
        let lx = px + trunc(lnk.x * pw) as i64;
        let ly = py + trunc(lnk.y * ph) as i64;
        let lw = max(8, trunc(lnk.w * pw) as i64);
        let lh = max(6, trunc(lnk.h * ph) as i64);
        if lx + lw <= px + pw && ly + lh <= py + ph {
            raster::fill_rect(c, lx, ly + lh - 1, lw, 1, raster::rgba(37, 99, 235, 160));
        }
    }

    // Document annotations belong to the page, unlike search and edit overlays.
    for a in doc.annotations {
        if a.deleted || a.page_index != index { continue; }
        let ax = px + trunc(a.x * pw) as i64;
        let ay = py + trunc(a.y * ph) as i64;
        let aw = max(8, trunc(a.w * pw) as i64);
        let ah = max(6, trunc(a.h * ph) as i64);
        if ax + aw <= px + pw && ay + ah <= py + ph {
            if a.kind == pdf::TOOL_HIGHLIGHT {
                let ar = ((a.color_rgb >> 16) & 0xFF) as! u8;
                let ag = ((a.color_rgb >> 8) & 0xFF) as! u8;
                let ab = (a.color_rgb & 0xFF) as! u8;
                raster::fill_rounded_rect(c, ax, ay, aw, ah, 2, raster::rgba(ar, ag, ab, 96));
            } else if a.kind == pdf::TOOL_UNDERLINE {
                raster::fill_rect(c, ax, ay + ah - 2, aw, 2, raster::hex(a.color_rgb));
            } else if a.kind == pdf::TOOL_STRIKEOUT {
                raster::fill_rect(c, ax, ay + ah / 2, aw, 2, raster::hex(a.color_rgb));
            } else if a.kind == pdf::TOOL_STAMP {
                let sc = raster::hex(if a.color_rgb != 0 { a.color_rgb } else { 0xDC2626 });
                raster::fill_rounded_rect(c, ax, ay, aw, ah, 6, raster::rgba(sc.r, sc.g, sc.b, 20));
                raster::stroke_rounded_rect(c, ax, ay, aw, ah, 6, 2, sc);
                if aw > 12 && ah > 12 {
                    raster::stroke_rounded_rect(c, ax + 3, ay + 3, aw - 6, ah - 6, 4, 1, sc);
                }
                let lbl = if a.text.len > 0 { a.text[..] } else { "APPROVED" };
                raster::button_text(c, ax + 4, ay + 2, max(1, aw - 8), max(1, ah - 4), lbl, clamp(ah / 2, 10, 18), sc, true);
            } else {
                if a.kind == pdf::TOOL_FREETEXT {
                    let note_bg = if pal.dark { raster::rgba(38, 43, 52, 230) } else { raster::rgba(255, 251, 235, 224) };
                    raster::fill_rounded_rect(c, ax, ay, aw, ah, 4, note_bg);
                }
                raster::stroke_rounded_rect(c, ax, ay, aw, ah, 4, 2, raster::hex(a.color_rgb));
            }
            if a.kind == pdf::TOOL_FREETEXT {
                let active = !thumbnail && a.id == spec.editing;
                let end = if !active || spec.caret_byte < 0 || spec.caret_byte > a.text.len { a.text.len } else { spec.caret_byte };
                let anchor = if spec.anchor_byte < 0 || spec.anchor_byte > a.text.len { end } else { spec.anchor_byte };
                let pen = if active { raster::measure_canvas_text(c,a.text[..end],12) } else { 0 };
                let origin = ax+3-prompt_scroll(pen,aw-7);
                if active && anchor != end && !a.placeholder {
                    let start = raster::measure_canvas_text(c,a.text[..anchor],12);
                    let x0 = max(ax+2,origin+min(start,pen));
                    let x1 = min(ax+aw-2,origin+max(start,pen));
                    if x1 > x0 { raster::fill_rect(c,x0,ay+2,x1-x0,min(15,ah-4),pal.panel_strong); }
                }
                raster::draw_text_clipped(c,origin,ay+2,a.text[..],12,pal.page_ink,ax+2,ay,ax+aw-2,ay+ah);
                if active { raster::fill_rect(c,origin+1+pen,ay+2,1,min(15,ah-4),pal.accent); }
            }
        }
    }

    if thumbnail { return true; }
    // Active PDF text drag-selection overlay
    if spec.sel_active && index == doc.active_page {
        let sx0 = px + trunc(min(spec.sel_x0, spec.sel_x1) * pw) as i64;
        let sy0 = py + trunc(min(spec.sel_y0, spec.sel_y1) * ph) as i64;
        let sx1 = px + trunc(max(spec.sel_x0, spec.sel_x1) * pw) as i64;
        let sy1 = py + trunc(max(spec.sel_y0, spec.sel_y1) * ph) as i64;
        if sx1 > sx0 + 2 && sy1 > sy0 + 2 {
            raster::fill_rounded_rect(c, sx0, sy0, sx1 - sx0, sy1 - sy0, 2, raster::rgba(37, 99, 235, 72));
            raster::stroke_rounded_rect(c, sx0, sy0, sx1 - sx0, sy1 - sy0, 2, 1, raster::rgba(37, 99, 235, 180));
        }
    }
    // Draw PdfEvidenceOverlay regions & labels on active page
    for ev in doc.evidence {
        if ev.page_index != index { continue; }
        let ex = px + trunc(ev.x_norm * pw) as i64;
        let ey = py + trunc(ev.y_norm * ph) as i64;
        let ew = max(8, trunc(ev.w_norm * pw) as i64);
        let eh = max(8, trunc(ev.h_norm * ph) as i64);
        if ex + ew <= px + pw && ey + eh <= py + ph {
            raster::stroke_rounded_rect(c, ex, ey, ew, eh, 4, if ev.active { 3 } else { 1 }, pal.blue);
            if ev.label.len > 0 {
                raster::draw_text_clipped(c, ex + 6, ey + 6, ev.label[..], 12, pal.ink, ex + 2, ey + 2, ex + ew - 4, ey + eh - 2);
            }
        }
    }

    return true;
}

fn blit_pdf_page(c: raster::Canvas&, image: const u8[:], pw: i64, ph: i64, rot: i64, left: i64, top: i64) {
    let d = c.dpr;
    if left*d >= c.width || top*d >= c.height { return; }
    let stride = 1+pw*d*4;
    let sideways = rot == 90 || rot == 270;
    let dw = if sideways { ph } else { pw };
    let dh = if sideways { pw } else { ph };
    for y in min(dh*d,c.height-top*d) {
        for x in min(dw*d,c.width-left*d) {
            let u = if rot == 90 { y } else if rot == 180 { pw*d-1-x } else if rot == 270 { pw*d-1-y } else { x };
            let v = if rot == 90 { ph*d-1-x } else if rot == 180 { ph*d-1-y } else if rot == 270 { x } else { y };
            let off = v*stride+1+u*4;
            let q = (top*d+y)*c.stride+1+(left*d+x)*4;
            for k in 4 { c.pixels[q+k] = image[off+k]; }
        }
    }
}

struct PdfThumbnail {
    start: i64 = 0,
    limit: i64 = 0,
    offset: i64 = 0,
    width: i64 = 0,
    height: i64 = 0,
}

// Body text at thumbnail size is often only two pixels tall. Rasterize at
// three times the preview size to keep it above the six-pixel font floor,
// then average the opaque sheet pixels before retaining the preview.
const PDF_PREVIEW_SCALE: i64 = 3;

fn reduce_pdf_preview(c: const raster::Canvas&, pixels: u8[>..]&) {
    let factor = PDF_PREVIEW_SCALE;
    let samples = factor*factor;
    for y in c.height/factor {
        pixels.push(0);
        for x in c.width/factor {
            let origin = y*factor*c.stride + 1 + x*factor*4;
            var red = 0;
            var green = 0;
            var blue = 0;
            for dy in factor {
                for dx in factor {
                    let i = origin + dy*c.stride + 4*dx;
                    red += c.pixels[i];
                    green += c.pixels[i+1];
                    blue += c.pixels[i+2];
                }
            }
            pixels.push(((red+samples/2)/samples) as! u8);
            pixels.push(((green+samples/2)/samples) as! u8);
            pixels.push(((blue+samples/2)/samples) as! u8);
            pixels.push(255);
        }
    }
}

// Reuse the loaded fonts and one page raster. Retain only the visible
// thumbnails and their command ranges, including after page reordering.
fn pdf_previews(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&, rail: PdfRail,
                pal: kgpui_theme::Palette, cards: PdfThumbnail[>..]&, pixels: u8[>..]&) -> bool {
    if rail.count == 0 { return true; }
    cards.resize(rail.count,PdfThumbnail { .. });
    for cmd,i in doc.draw_cmds {
        let slot = cmd.page_index - rail.first;
        if slot < 0 || slot >= rail.count { continue; }
        if cards[slot].limit == 0 { cards[slot].start = i; }
        cards[slot].limit = i+1;
    }
    let w = max(1, rail.preview_w - 6);
    let h = max(1, rail.preview_h - 6);
    for slot in rail.count {
        let index = rail.first+slot;
        let page = doc.pages[index];
        if page.width_pt < 1 || page.height_pt < 1 { return false; }
        let side = page.rotation_deg == 90 || page.rotation_deg == 270;
        let scale = min((if side { h } else { w })/(page.width_pt as f64),
                        (if side { w } else { h })/(page.height_pt as f64));
        let pw = max(1,trunc(page.width_pt*scale+0.5) as i64);
        let ph = max(1,trunc(page.height_pt*scale+0.5) as i64);
        let cmds = doc.draw_cmds[cards[slot].start..cards[slot].limit];
        // Fit the rounded tile again before supersampling. Multiplying the
        // fractional width can otherwise put a full-page command past its edge.
        let fitted = min(pw/(page.width_pt as f64),ph/(page.height_pt as f64));
        if !paint_pdf_page(c,spec,doc,index,cmds,fitted*PDF_PREVIEW_SCALE,
                           pw*PDF_PREVIEW_SCALE,ph*PDF_PREVIEW_SCALE,pal,true) { return false; }
        cards[slot].offset = pixels.len;
        cards[slot].width = pw;
        cards[slot].height = ph;
        reduce_pdf_preview(c,pixels);
    }
    return true;
}

fn render_pdf_surface(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) -> bool {
    if doc.active_page < 0 || doc.active_page >= doc.pages.len || spec.height < 80 { return false; }
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PDF);
    let page = doc.pages[doc.active_page];
    if page.width_pt < 1 || page.height_pt < 1 { return false; }
    let _,scale,pw,ph,left,top = pdf_layout(spec,doc);
    let rail = pdf_rail(spec,doc);
    let bar_h = if spec.width <= 480 { 76 } else { 40 };
    let two_page = spec.view_mode == PDF_VIEW_TWO_PAGE && doc.active_page + 1 < doc.pages.len && spec.width >= 900;
    let cont_next = spec.view_mode == PDF_VIEW_CONTINUOUS && doc.active_page + 1 < doc.pages.len;
    var p1_buf: u8[>..] = [];
    var p2_buf: u8[>..] = [];
    var w2: i64 = pw;
    var h2: i64 = ph;
    var ok1 = false;
    var ok2 = false;
    var image: u8[>..] = [];
    if two_page {
        let gap = 16;
        let area_w = max(200, spec.width - rail.width - 36);
        let half_w = max(80, (area_w - gap) / 2);
        let s2 = min(scale, half_w / (page.width_pt as f64));
        w2 = max(1, trunc(page.width_pt * s2 + 0.5) as i64);
        h2 = max(1, trunc(page.height_pt * s2 + 0.5) as i64);
        ok1 = paint_pdf_page(c, spec, doc, doc.active_page, doc.draw_cmds[..], s2, w2, h2, pal, false);
        if ok1 { p1_buf.append(c.pixels[..]); }
        ok2 = paint_pdf_page(c, spec, doc, doc.active_page + 1, doc.draw_cmds[..], s2, w2, h2, pal, false);
        if ok2 { p2_buf.append(c.pixels[..]); }
    } else {
        if !paint_pdf_page(c,spec,doc,doc.active_page,doc.draw_cmds[..],scale,pw,ph,pal,false) { return false; }
        image.append(c.pixels[..]);
        if cont_next {
            ok2 = paint_pdf_page(c, spec, doc, doc.active_page + 1, doc.draw_cmds[..], scale, pw, ph, pal, false);
            if ok2 { p2_buf.append(c.pixels[..]); }
        }
    }
    var cards: PdfThumbnail[>..] = [];
    if !pdf_previews(c,spec,doc,rail,pal,cards,image) { return false; }
    if !raster::init(c,spec.width,spec.height,if pal.dark { raster::hex(0x111827) } else { pal.bg }) { return false; }
    let sideways_main = page.rotation_deg == 90 || page.rotation_deg == 270;
    let main_w = if sideways_main { ph } else { pw };
    let main_h = if sideways_main { pw } else { ph };
    let eff_left = left + pdf_pan_clamp(spec.pan_x, 2048);
    let eff_top = top + pdf_pan_clamp(spec.pan_y, 2048);
    let page_edge = if pal.dark { raster::hex(0x3B4252) } else { raster::hex(0xC4CBD4) };
    if two_page {
        let gap = 16;
        let sx0 = rail.width + max(12, (spec.width - rail.width - (w2 * 2 + gap)) / 2);
        let sy0 = bar_h + max(12, (spec.height - bar_h - PDF_STATUS_H - h2) / 2);
        if ok1 {
            raster::box_shadow_clipped(c, sx0, sy0, w2, h2, 0, 5, 16, raster::rgba(20, 28, 45, 32), rail.width, bar_h, spec.width, spec.height - PDF_STATUS_H);
            blit_pdf_page(c, p1_buf[..], w2, h2, page.rotation_deg, sx0, sy0);
            raster::stroke_rect(c, sx0 - 1, sy0 - 1, w2 + 2, h2 + 2, 1, page_edge);
        }
        if ok2 {
            let sx1 = sx0 + w2 + gap;
            raster::box_shadow_clipped(c, sx1, sy0, w2, h2, 0, 5, 16, raster::rgba(20, 28, 45, 32), rail.width, bar_h, spec.width, spec.height - PDF_STATUS_H);
            blit_pdf_page(c, p2_buf[..], w2, h2, doc.pages[doc.active_page + 1].rotation_deg, sx1, sy0);
            raster::stroke_rect(c, sx1 - 1, sy0 - 1, w2 + 2, h2 + 2, 1, page_edge);
        }
    } else {
        raster::box_shadow_clipped(c, eff_left, eff_top, main_w, main_h, 0, 6, 20,
            if pal.dark { raster::rgba(0, 0, 0, 90) } else { raster::rgba(20, 28, 45, 34) },
            rail.width, bar_h, spec.width, spec.height - PDF_STATUS_H);
        blit_pdf_page(c, image[..], pw, ph, page.rotation_deg, eff_left, eff_top);
        raster::stroke_rect(c, eff_left - 1, eff_top - 1, main_w + 2, main_h + 2, 1, page_edge);
        if cont_next && ok2 {
            let ny = eff_top + main_h + 18;
            if ny < spec.height - PDF_STATUS_H {
                raster::box_shadow_clipped(c, eff_left, ny, main_w, main_h, 0, 6, 20,
                    if pal.dark { raster::rgba(0, 0, 0, 90) } else { raster::rgba(20, 28, 45, 34) },
                    rail.width, bar_h, spec.width, spec.height - PDF_STATUS_H);
                blit_pdf_page(c, p2_buf[..], pw, ph, doc.pages[doc.active_page + 1].rotation_deg, eff_left, ny);
                raster::stroke_rect(c, eff_left - 1, ny - 1, main_w + 2, main_h + 2, 1, page_edge);
            }
        }
    }
    if rail.width > 0 {
        let content_h = max(0, spec.height - 40 - PDF_STATUS_H);
        raster::fill_rect(c, 0, 40, 36, content_h, pal.panel_soft);
        raster::fill_rect(c, 35, 40, 1, content_h, pal.line);
        raster::fill_rect(c, 36, 40, rail.width - 37, content_h, pal.panel);
        raster::fill_rect(c, rail.width - 1, 40, 1, content_h, pal.line);
        let ring = if pal.dark { raster::hex(0xEF5350) } else { raster::hex(0xD93829) };
        // 36px left vertical navigation icon strip: Thumbnails / Outlines / Annotations
        let tab_ys: i64[3] = [48, 86, 124];
        for ti in 3 {
            let ty = tab_ys[ti];
            let act = ti == spec.rail_tab;
            if act {
                raster::fill_rounded_rect(c, 4, ty, 28, 28, 6, pal.panel);
                raster::fill_rect(c, 0, ty + 4, 3, 20, ring);
            }
            let ic = if act { ring } else { pal.muted };
            if ti == 0 {
                for k in 4 { raster::stroke_rect(c, 11 + (k % 2) * 8, ty + 7 + (k / 2) * 8, 6, 6, 1, ic); }
            } else if ti == 1 {
                for k in 3 {
                    raster::fill_rect(c, 10, ty + 8 + k * 5, 2, 2, ic);
                    raster::fill_rect(c, 14, ty + 8 + k * 5, 11 - (k % 2) * 3, 2, ic);
                }
            } else {
                raster::stroke_rect(c, 10, ty + 7, 16, 12, 1, ic);
                raster::fill_rect(c, 13, ty + 11, 10, 1, ic);
                raster::fill_rect(c, 13, ty + 14, 7, 1, ic);
            }
        }
        if spec.rail_tab == PDF_RAIL_OUTLINES {
            let hdr = if spec.english { "Bookmarks / Outlines" } else { "目录大纲" };
            raster::draw_text(c, 44, 46, hdr, 12, pal.ink);
            raster::button_text(c, rail.width - 28, 40, 24, 24, "×", 14, pal.muted);
            raster::fill_rect(c, 36, 66, rail.width - 37, 1, pal.line);
            if doc.outlines.len == 0 {
                let empty_msg = if spec.english { "No bookmarks" } else { "此文档无书签目录" };
                raster::draw_text(c, 44, 78, empty_msg, 11, pal.muted);
            } else {
                var oy = 74;
                for item in doc.outlines {
                    if oy + 24 > spec.height - PDF_STATUS_H { break; }
                    let act = item.page_index == doc.active_page;
                    if act { raster::fill_rounded_rect(c, 40, oy, rail.width - 46, 22, 4, pal.panel_strong); }
                    let indent = clamp(item.depth, 0, 3) * 10;
                    raster::draw_text_clipped(c, 46 + indent, oy + 4, item.title[..], 11,
                        if act { ring } else { pal.ink }, 42, oy, rail.width - 28, oy + 22);
                    let pg = str(item.page_index + 1);
                    raster::draw_text(c, rail.width - 24, oy + 4, pg[..], 10, pal.muted);
                    oy += 26;
                }
            }
        } else if spec.rail_tab == PDF_RAIL_ANNOTS {
            let hdr = if spec.english { "Annotations" } else { "批注列表" };
            raster::draw_text(c, 44, 46, hdr, 12, pal.ink);
            raster::button_text(c, rail.width - 28, 40, 24, 24, "×", 14, pal.muted);
            raster::fill_rect(c, 36, 66, rail.width - 37, 1, pal.line);
            if doc.annotations.len == 0 {
                let empty_msg = if spec.english { "No annotations" } else { "暂无批注" };
                raster::draw_text(c, 44, 78, empty_msg, 11, pal.muted);
            } else {
                var ay = 74;
                for a in doc.annotations {
                    if ay + 26 > spec.height - PDF_STATUS_H { break; }
                    let act = a.page_index == doc.active_page;
                    if act { raster::fill_rounded_rect(c, 40, ay, rail.width - 46, 24, 4, pal.panel_strong); }
                    let pg = str("P", a.page_index + 1);
                    raster::draw_text(c, 44, ay + 5, pg[..], 10, ring);
                    let txt = if a.text.len > 0 { a.text[..] } else if spec.english { "Highlight" } else { "高亮批注" };
                    raster::draw_text_clipped(c, 66, ay + 5, txt, 11, pal.ink, 64, ay, rail.width - 8, ay + 24);
                    ay += 28;
                }
            }
        } else {
            // WPS-style Thumbnail Panel Header + Close "×"
            let thdr = if spec.english { "Thumbnails" } else { "缩略图" };
            raster::draw_text(c, 44, 46, thdr, 12, pal.ink);
            raster::button_text(c, rail.width - 28, 40, 24, 24, "×", 14, pal.muted);
            raster::fill_rect(c, 36, 66, rail.width - 37, 1, pal.line);

            let pane_w = max(48, rail.width - 48);
            for card,slot in cards {
                let y = PDF_RAIL_TOP + slot * (rail.card_h + PDF_RAIL_GAP);
                if y + rail.card_h > rail.bottom { break; }
                let index = rail.first + slot;
                let active = index == doc.active_page;
                let tw = max(24, min(rail.preview_w, pane_w - 14));
                let th = max(32, rail.preview_h);
                let px0 = 36 + max(6, (pane_w - tw) / 2);
                let py0 = y + 2;
                // Tight 2px active crimson border hugging ONLY the page card (page number outside below)
                if active {
                    raster::fill_rounded_rect(c, px0 - 3, py0 - 3, tw + 6, th + 6, 4, ring);
                }
                raster::fill_rounded_rect(c, px0, py0, tw, th, 2, page_edge);
                raster::fill_rounded_rect(c, px0 + 1, py0 + 1, tw - 2, th - 2, 1, pal.page_sheet);
                let rot = doc.pages[index].rotation_deg;
                let side = rot == 90 || rot == 270;
                let dx = max(1, (tw - (if side { card.height } else { card.width })) / 2);
                let dy = max(1, (th - (if side { card.width } else { card.height })) / 2);
                blit_pdf_page(c, image[card.offset..], card.width, card.height, rot, px0 + dx, py0 + dy);
                let label = str(index + 1);
                let lw = raster::measure_canvas_text(c, label[..], 11);
                raster::draw_text(c, px0 + (tw - lw) / 2, py0 + th + 4, label[..], 11, if active { ring } else { pal.muted });
            }
            if doc.pages.len > rail.count && rail.count > 0 {
                draw_v_scrollbar(c, rail.width - 11, 70, max(0, rail.bottom - 74), rail.count, doc.pages.len, rail.first, pal);
            }
            // WPS-style Thumbnail Size Zoom Slider (⊖—●—⊕) at rail bottom
            let sly = spec.height - PDF_STATUS_H - 28;
            raster::fill_rect(c, 36, sly, rail.width - 37, 28, pal.panel_soft);
            raster::fill_rect(c, 36, sly, rail.width - 37, 1, pal.line);
            let sl_left = 60;
            let sl_right = max(sl_left + 20, rail.width - 24);
            let sl_span = sl_right - sl_left;
            raster::draw_text(c, 45, sly + 6, "−", 13, pal.muted);
            raster::draw_text(c, sl_right + 5, sly + 6, "+", 13, pal.muted);
            raster::fill_rounded_rect(c, sl_left, sly + 13, sl_span, 3, 1, pal.line_strong);
            let pct = clamp(spec.thumb_scale, 0, 100);
            let knob = sl_left + (pct * sl_span) / 100;
            raster::fill_rect(c, sl_left, sly + 13, max(1, knob - sl_left), 3, ring);
            raster::fill_rounded_rect(c, knob - 5, sly + 9, 10, 10, 5, ring);
            raster::fill_rounded_rect(c, knob - 3, sly + 11, 6, 6, 3, pal.panel);
        }
    }
    if doc.pages.len > 1 {
        draw_v_scrollbar(c, spec.width - 11, bar_h + 4, max(0, spec.height - bar_h - PDF_STATUS_H - 8), 1, doc.pages.len, doc.active_page, pal);
    }
    pdf_toolbar(c,spec,doc,trunc(scale*100.0+0.5) as i64);
    // 28px WPS-style PDF bottom status bar with page counter & universal zoom slider
    let sy = spec.height - PDF_STATUS_H;
    raster::fill_rect(c, 0, sy, spec.width, PDF_STATUS_H, pal.panel);
    raster::fill_rect(c, 0, sy, spec.width, 1, pal.line);
    let pg_status = str(if spec.english { "Page " } else { "第 " }, doc.active_page + 1,
                        if spec.english { " of " } else { " / " }, doc.pages.len,
                        if spec.english { "" } else { " 页" });
    raster::draw_text(c, 12, sy + 7, pg_status[..], 12, pal.muted);
    let fit_lbl = if doc.fit_mode == pdf::FIT_WIDTH {
        if spec.english { "Fit Width" } else { "适合页宽" }
    } else {
        if spec.english { "Fit Page" } else { "适合整页" }
    };
    if spec.width >= 520 {
        raster::button_text(c, 130, sy + 4, 78, 20, fit_lbl, 11, pal.muted);
    }
    if spec.width >= 640 {
        let modes: const u8[:][3] = if spec.english { ["Single", "Scroll", "2-Page"] } else { ["单页", "连续", "双页"] };
        let ring = if pal.dark { raster::hex(0xEF5350) } else { raster::hex(0xD93829) };
        for mi in 3 {
            let mx = 214 + mi * 46;
            let act = mi == spec.view_mode;
            if act { raster::fill_rounded_rect(c, mx, sy + 4, 42, 20, 4, pal.panel_strong); }
                raster::button_text(c, mx, sy + 4, 42, 20, modes[mi], 11, if act { ring } else { pal.muted });
        }
    }
    if spec.width >= 720 {
        let ec_lbl = if spec.english { "Eye Care" } else { "护眼模式" };
        if spec.eye_care {
            raster::fill_rounded_rect(c, 362, sy + 4, 72, 20, 4, raster::hex(0xD1FAE5));
        }
        raster::fill_rounded_rect(c, 368, sy + 11, 6, 6, 3, if spec.eye_care { raster::hex(0x16A34A) } else { pal.muted });
        raster::button_text(c, 374, sy + 4, 60, 20, ec_lbl, 11, if spec.eye_care { raster::hex(0x15803D) } else { pal.muted });
    }
    draw_status_zoom(c, spec.width, sy, trunc(scale * 100.0 + 0.5) as i64, pal,
                     if pal.dark { raster::hex(0xEF5350) } else { raster::hex(0xD93829) }, spec.width <= 420);
    if spec.organizer && !spec.readonly { pdf_organizer(c,spec,doc); }
    return true;
}
