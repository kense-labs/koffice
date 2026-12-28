// PDF toolbar, scrollable thumbnail rail and page canvas.
namespace koffice_surface;
import std;
import math;
import koffice_raster;
import kgpui;
import koffice_pdf;
import .md_prompt;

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
    let p = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_PDF);
    let s = spec.search;
    let x,y,w = pdf_search_rect(spec.width,s);
    raster::fill_rounded_rect(c,x,y,w,30,8,p.panel_soft);
    raster::draw_icon(c,raster::ICON_SEARCH,x+6,y+7,14,p.muted);
    if w < 40 { return; }
    if s.focused { raster::stroke_rect(c,x,y,w,30,1,p.accent); }
    let label = if s.query.len > 0 { s.query[..] } else if spec.english { "Search" } else { "搜索" };
    let end = if s.query.len == 0 { x+w-45 } else { x+w-135 };
    raster::draw_text_clipped(c,x+24,y+6,label,13,p.body,x+20,y,end,y+30);
    if s.query.len > 0 {
        raster::draw_text_clipped(c,end,y+7,str(s.current," / ",s.count),12,p.body,end,y,x+w-72,y+30);
        raster::draw_text(c,x+w-65,y+5,"×",14,p.body);
    }
    let ink = if s.count > 0 { p.ink } else { p.muted };
    // The bundled fonts lack U+2303 and U+2304. Center each chevron in its 24-point target.
    for i in 2 {
        let cx = x+w-36+24*i;
        let dy = if i == 0 { 2 } else { -2 };
        raster::draw_line(c,cx-4,y+15+dy,cx,y+15-dy,ink);
        raster::draw_line(c,cx,y+15-dy,cx+4,y+15+dy,ink);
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

fn pdf_organizer_button(width: i64, action: i64) -> i64,i64,i64 {
    let x = (width-308)/2;
    if action == PDF_ORG_INSERT { return x+12,210,284; }
    if action == PDF_ORG_PREV { return x+12,87,62; }
    if action == PDF_ORG_NEXT { return x+234,87,62; }
    if action == PDF_ORG_NAV { return x+12,169,92; }
    if action == PDF_ORG_ROTATE { return x+108,169,92; }
    if action == PDF_ORG_CLOSE { return x+204,169,92; }
    return x+12+96*(action-PDF_ORG_EARLIER),128,92;
}

fn pdf_organizer_hit(width: i64, x: i64, y: i64) -> i64 {
    let left = (width-308)/2;
    if x < left || x >= left+308 || y < 44 || y >= 248 { return PDF_ORG_CLOSE; }
    for i in PDF_ORG_INSERT {
        let bx,by,bw = pdf_organizer_button(width,i+1);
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
    if action == PDF_ORG_INSERT { return pdf::can_insert_blank_page(doc); }
    if action == PDF_ORG_ROTATE { return doc.insert_allowed; }
    return action == PDF_ORG_NAV;
}

fn pdf_organizer(c: raster::Canvas&, spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) {
    let p = kgpui_theme::palette(spec.theme_mode,kgpui_theme::SURFACE_PDF);
    let en = spec.english;
    let confirm = spec.confirm_delete;
    let x = (spec.width-308)/2;
    raster::fill_rounded_rect(c,x,44,308,204,8,p.line_strong);
    raster::fill_rounded_rect(c,x+1,45,306,202,7,p.panel);
    let title = if confirm { if en { "Delete the selected page?" } else { "确定删除选中的页面？" } }
        else if en { "Organize PDF pages" } else { "整理 PDF 页面" };
    raster::draw_text(c,x+12,55,title,15,p.ink);
    let counter = str(doc.active_page+1," / ",doc.pages.len);
    raster::draw_text(c,x+154-raster::measure_canvas_text(c,counter[..],14)/2,92,counter[..],14,p.ink);
    let labels: const u8[:][9] = [
        if en { "Prev" } else { "上一页" }, if en { "Next" } else { "下一页" },
        if en { "Earlier" } else { "前移" }, if en { "Later" } else { "后移" },
        if confirm { if en { "Confirm" } else { "确认删除" } } else if en { "Delete" } else { "删除" },
        if en { "Thumbnails" } else { "切换缩略图" }, if en { "Cancel" } else { "取消" },
        if en { "Rotate right" } else { "向右旋转" },
        if en { "Insert blank page after selection" } else { "在所选页后插入空白页" }
    ];
    for i in PDF_ORG_INSERT {
        let bx,by,bw = pdf_organizer_button(spec.width,i+1);
        let enabled = pdf_organizer_enabled(i+1,doc,confirm);
        let ink = if !enabled { p.muted } else if i+1 == PDF_ORG_DELETE { p.red } else { p.ink };
        raster::fill_rounded_rect(c,bx,by,bw,28,6,if enabled { p.panel_strong } else { p.panel_soft });
        raster::draw_text(c,bx+(bw-raster::measure_canvas_text(c,labels[i],12))/2,by+6,labels[i],12,ink);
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
    let p = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_PDF);
    let w = spec.width;
    let save_x = if w > 960 || w <= 480 { 67 } else { 8 };
    raster::fill_rounded_rect(c,save_x,5,67,30,8,p.line_strong);
    raster::fill_rounded_rect(c,save_x+1,6,65,28,7,p.panel);
    if spec.save_failed || spec.saved {
        let message = if spec.save_failed { if spec.english { "Save failed" } else { "保存失败" } }
            else if spec.english { "Saved" } else { "已保存" };
        let status_x = save_x + (67-raster::measure_canvas_text(c,message,11))/2;
        raster::draw_text_clipped(c,status_x,12,message,11,if spec.save_failed { p.red } else { p.body },save_x,5,save_x+67,35);
    } else {
        raster::draw_icon(c,raster::ICON_SAVE,save_x+10,12,14,p.body);
        raster::draw_text(c,save_x+30,10,if spec.english { "Save" } else { "保存" },13,p.body);
    }
    if w <= 480 {
        raster::draw_icon(c, raster::ICON_HIGHLIGHT, 157, 13, 14, p.body);
        raster::fill_rounded_rect(c, 192, 6, 30, 30, 8, p.panel_strong);
        raster::fill_rect(c, 198, 16, 18, 9, raster::hex(0xFFF0BE));
        raster::draw_text(c, 242, 11, "...", 14, p.body);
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
            raster::draw_text(c,x+11,8,"S",14,p.body);
            raster::fill_rect(c,x+9,17,12,1,p.body);
        } else if i == 4 {
            raster::draw_line(c,x+8,24,x+20,11,p.body);
            raster::draw_line(c,x+11,24,x+22,13,p.body);
        } else if i == 5 {
            raster::draw_text(c,x+11,8,"T",14,p.body);
        } else { raster::draw_icon(c,icons[i],x+8,11,14,p.body); }
    }
    if long_bar {
        for x in [142,217,257,555] { raster::fill_rect(c,x+delta,5,1,30,p.line); }
        raster::fill_rounded_rect(c,456+delta,3,30,30,7,p.panel_soft);
        raster::fill_rect(c,462+delta,13,17,9,raster::hex(0xFFF0BE));
        for i in 3 { raster::fill_rect(c,496+delta,13+i*5,13,1,p.muted); }
        raster::stroke_rect(c,530+delta,13,10,12,1,p.muted);
    }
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
    let p = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_PDF);
    let w = spec.width;
    raster::fill_rect(c,0,0,w,39,p.panel);
    raster::fill_rect(c,0,39,w,1,p.line_strong);
    if !spec.readonly { pdf_edit_tools(c,spec,doc); }
    if w <= 480 {
        raster::fill_rect(c, 0, 39, w, 37, p.panel);
        pdf_search_bar(c,spec);
        raster::draw_text(c, w-70, 46, str(doc.active_page+1," / ",doc.pages.len), 13, p.body);
        raster::fill_rect(c, 0, 75, w, 1, p.line_strong);
        return;
    }
    if w >= 640 {
        let back,next,size = pdf_page_buttons(w);
        raster::draw_text(c,back+size/2-2,9,"‹",15,p.muted);
        raster::draw_text(c,next+size/2-3,9,"›",15,p.muted);
    }
    if w >= 900 {
        let right = w-351;
        raster::fill_rounded_rect(c,right+32,5,38,30,8,p.panel_soft);
        raster::draw_text(c,right+47,10,str(doc.active_page+1),13,p.ink);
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

const PDF_RAIL_TOP: i64 = 54;
const PDF_RAIL_GAP: i64 = 10;

// The thumbnail grid uses a fixed 3:4 preview. Page rotation and document
// zoom change its contents, never the positions of the navigation buttons.
fn pdf_rail(spec: PdfSurfaceSpec, doc: const pdf::PdfDocument&) -> PdfRail {
    if !spec.show_thumbnails || !doc.nav_open || spec.width <= 640 { return PdfRail { .. }; }
    let compact = spec.width <= 1120;
    let width = if compact { 160 } else { 184 };
    let inset = if compact { 8 } else { 10 };
    // Reserve the separator, stable scrollbar gutter, and both side insets.
    let card_w = width - 1 - 11 - 2 * inset;
    let preview_w = card_w - 4 - 18 - 6 - 4;
    let preview_h = (preview_w*4+1)/3;
    let card_h = preview_h + 12;
    let step = card_h + PDF_RAIL_GAP;
    let space = max(0,spec.height-PDF_RAIL_TOP);
    let visible = max(1,(space+PDF_RAIL_GAP)/step);
    let first = max(0,doc.active_page+1-visible);
    let count = min(doc.pages.len-first,(space+step-1)/step);
    return PdfRail { width:width,inset:inset,card_w:card_w,card_h:card_h,first:first,count:count,
                     preview_w:preview_w,preview_h:preview_h,bottom:spec.height };
}

fn pdf_thumbnail_hit(rail: PdfRail, x: i64, y: i64) -> i64 {
    if x < rail.inset || x >= rail.inset+rail.card_w || y < PDF_RAIL_TOP || y >= rail.bottom { return -1; }
    let step = rail.card_h + PDF_RAIL_GAP;
    let offset = y-PDF_RAIL_TOP;
    if offset/step >= rail.count || offset%step >= rail.card_h { return -1; }
    return rail.first + offset/step;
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
    if !raster::init(c,pw,ph,pal.page_sheet) { return false; }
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
            let sw = max(1, trunc(cmd.stroke_pt * sx) as i64);
            let lx = min(x0, x1); let ly = min(y0, y1);
            let lw = max(sw, abs(x1 - x0)); let lh = max(sw, abs(y1 - y0));
            if lx >= px && ly >= py && lx + lw <= px + pw && ly + lh <= py + ph {
                raster::draw_line(c, x0, y0, x1, y1, col);
            }
        } else if cmd.kind == pdf::DRAW_TEXT && cmd.text_len > 0 {
            let tx = px + trunc((cmd.x - page.left) * sx) as i64;
            let ty = py + trunc((page_h_pt + page.bottom - cmd.y - cmd.font_pt) * sy) as i64;
            let fpx = max(if thumbnail { 6 } else { 9 }, min(32, trunc(cmd.font_pt * sy) as i64));
            let txt = doc.cmd_text_pool[cmd.text_off..cmd.text_off + cmd.text_len];
            let hit = spec.search.hit;
            if !thumbnail && spec.search.current > 0 && hit.page_index == index {
                let start = page.text_off + hit.offset - cmd.search_off;
                let a = max(0,start);
                let b = min(txt.len,start+hit.length);
                if b > a {
                    let x = tx + raster::measure_canvas_text(c,txt[..a],fpx);
                    let len = raster::measure_canvas_text(c,txt[a..b],fpx);
                    raster::fill_rect(c,x,ty,len,fpx+2,raster::hex(0xFFE680));
                }
            }
            raster::draw_text_clipped(c, tx, ty, txt, fpx, col, px + 4, py + 4, px + pw - 4, py + ph - 4);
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
            raster::stroke_rect(c, ax, ay, aw, ah, 2, raster::hex(a.color_rgb));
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
    // Draw PdfEvidenceOverlay regions & labels on active page
    for ev in doc.evidence {
        if ev.page_index != index { continue; }
        let ex = px + trunc(ev.x_norm * pw) as i64;
        let ey = py + trunc(ev.y_norm * ph) as i64;
        let ew = max(8, trunc(ev.w_norm * pw) as i64);
        let eh = max(8, trunc(ev.h_norm * ph) as i64);
        if ex + ew <= px + pw && ey + eh <= py + ph {
            raster::stroke_rect(c, ex, ey, ew, eh, if ev.active { 3 } else { 1 }, pal.blue);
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
    let w = rail.preview_w-2;
    let h = rail.preview_h-2;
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
    if !paint_pdf_page(c,spec,doc,doc.active_page,doc.draw_cmds[..],scale,pw,ph,pal,false) { return false; }
    let rail = pdf_rail(spec,doc);
    var cards: PdfThumbnail[>..] = [];
    var image: u8[>..] = [];
    image.append(c.pixels[..]);
    if !pdf_previews(c,spec,doc,rail,pal,cards,image) { return false; }
    if !raster::init(c,spec.width,spec.height,if pal.dark { raster::hex(0x111827) } else { pal.bg }) { return false; }
    blit_pdf_page(c,image[..],pw,ph,page.rotation_deg,left,top);
    if rail.width > 0 {
        raster::fill_rect(c,0,40,rail.width-1,spec.height-40,pal.panel);
        raster::fill_rect(c,rail.width-1,40,1,spec.height-40,pal.line);
        let x = rail.inset;
        for card,slot in cards {
            let y = PDF_RAIL_TOP+slot*(rail.card_h+PDF_RAIL_GAP);
            let index = rail.first+slot;
            let active = index == doc.active_page;
            if active {
                raster::fill_rounded_rect(c,x,y,rail.card_w,rail.card_h,8,pal.ink);
                raster::fill_rounded_rect(c,x+2,y+2,rail.card_w-4,rail.card_h-4,6,pal.panel_strong);
            }
            let label = str(index+1);
            let tx = x+11-raster::measure_canvas_text(c,label[..],12)/2;
            raster::draw_text_clipped(c,tx,y+6,label[..],12,if active { pal.ink } else { pal.muted },x+2,y+2,x+25,y+24);
            let tw = rail.preview_w;
            let th = rail.preview_h;
            raster::fill_rounded_rect(c,x+26,y+6,tw,th,3,pal.line);
            raster::fill_rounded_rect(c,x+27,y+7,tw-2,th-2,2,pal.page_sheet);
            let rot = doc.pages[index].rotation_deg;
            let side = rot == 90 || rot == 270;
            let dx = (tw - (if side { card.height } else { card.width }))/2;
            let dy = (th - (if side { card.width } else { card.height }))/2;
            blit_pdf_page(c,image[card.offset..],card.width,card.height,rot,x+26+dx,y+6+dy);
        }
    }
    pdf_toolbar(c,spec,doc,trunc(scale*100.0+0.5) as i64);
    if spec.organizer && !spec.readonly { pdf_organizer(c,spec,doc); }
    return true;
}
