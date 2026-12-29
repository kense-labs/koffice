// File tabs are indexed by the --open order. Closing a tab removes a visible
// slot but never changes the identity used by scripts, edits, or sheet cursors.
namespace koffice_workspace;
import std;
import json;
import path;
import koffice_grapheme;
import koffice_raster;
import kgpui;
import koffice_ui;

const FILE_BAR: i64 = 34;

struct FileTabs {
    start: i64,
    visible: i64,
    inset: i64,
    stride: i64,
}

fn multiple_files(ws: const DesktopWorkspace&) -> bool {
    for i in ws.tabs.len { if i != ws.active_tab && ws.tabs[i].open { return true; } }
    return false;
}

fn editor_height(ws: const DesktopWorkspace&) -> i64 {
    if ws.width >= 240 && ws.height >= 200 && multiple_files(ws) { return ws.height - FILE_BAR; }
    return ws.height;
}

fn file_tabs(ws: const DesktopWorkspace&) -> FileTabs {
    var count = 0;
    var current = 0;
    for i in ws.tabs.len {
        if !ws.tabs[i].open { continue; }
        if i == ws.active_tab { current = count; }
        count++;
    }
    let inset = if count * 112 > ws.width { FILE_BAR } else { 0 };
    let space = ws.width - inset * 2;
    let visible = max(1,min(count,space/112));
    return FileTabs {
        start: clamp(current-visible/2,0,max(0,count-visible)), visible: visible,
        inset: inset, stride: min(180,space/visible),
    };
}

fn adjacent_file(ws: const DesktopWorkspace&, delta: i64) -> i64 {
    var index = ws.active_tab;
    for _ in ws.tabs.len {
        index = (index + ws.tabs.len + delta) % ws.tabs.len;
        if ws.tabs[index].open { return index; }
    }
    return -1;
}

fn file_tab_close_hit(ws: const DesktopWorkspace&, x: i64) -> i64 {
    if !multiple_files(ws) || x < 0 || x >= ws.width { return -1; }
    let bar = file_tabs(ws);
    if bar.stride < 112 || x < bar.inset || x >= ws.width - bar.inset { return -1; }
    let rel = x - bar.inset;
    let slot = rel / bar.stride;
    let local_x = rel % bar.stride;
    if slot >= bar.visible || local_x < bar.stride - 18 { return -1; }
    var current = 0;
    for i in ws.tabs.len {
        if !ws.tabs[i].open { continue; }
        if current == bar.start + slot { return i; }
        current++;
    }
    return -1;
}

fn file_tab_hit(ws: const DesktopWorkspace&, x: i64) -> i64 {
    if x < 0 || x >= ws.width { return -1; }
    let bar = file_tabs(ws);
    if x < bar.inset { return adjacent_file(ws,-1); }
    if x >= ws.width - bar.inset { return adjacent_file(ws,1); }
    let slot = (x - bar.inset) / bar.stride;
    if slot >= bar.visible { return -1; }
    var current = 0;
    for i in ws.tabs.len {
        if !ws.tabs[i].open { continue; }
        if current == bar.start + slot { return i; }
        current++;
    }
    return -1;
}

fn file_label(canvas: const raster::Canvas&, name: const u8[:], width: i64, out: u8[>..]&) {
    if raster::measure_canvas_text(canvas,name,12) <= width { out.append(name); return; }
    let ext = path::ext(name);
    var tail = str("…",ext);
    if raster::measure_canvas_text(canvas,tail[..],12) > width/2 { tail.clear(); tail.append("…"); }
    let room = width - raster::measure_canvas_text(canvas,tail[..],12);
    var ends: i64[>..] = [];
    grapheme::offsets(name,ends);
    var left = 0;
    var right = ends.len;
    while left+1 < right {
        let mid = (left+right)/2;
        if raster::measure_canvas_text(canvas,name[..ends[mid]],12) <= room { left = mid; }
        else { right = mid; }
    }
    out.append(name[..ends[left]]);
    out.append(tail[..]);
}

fn render_file_bar(ws: const DesktopWorkspace&, canvas: raster::Canvas&, y: i64) -> bool {
    if y == ws.height { return true; }
    if ws.height > 4096/canvas.dpr { return false; }
    // Keep the editor's raster and append filter-zero scanlines for the strip.
    canvas.height = ws.height*canvas.dpr;
    canvas.pixels.resize(canvas.height*canvas.stride,0);
    let p = kgpui_theme::palette(ws.theme_mode,ws.tabs[ws.active_tab].surface);
    raster::fill_rect(canvas,0,y,ws.width,FILE_BAR,p.panel_soft);
    raster::fill_rect(canvas,0,y,ws.width,1,p.bg);
    let bar = file_tabs(ws);
    if bar.inset > 0 {
        for dir in [-1,1] {
            let x = if dir < 0 { bar.inset/2 } else { ws.width-bar.inset/2 };
            raster::draw_line(canvas,x-dir*2,y+13,x+dir*2,y+17,p.body);
            raster::draw_line(canvas,x+dir*2,y+17,x-dir*2,y+21,p.body);
        }
    }
    var slot = -bar.start;
    for i in ws.tabs.len {
        if slot >= bar.visible { break; }
        if !ws.tabs[i].open { continue; }
        if slot >= 0 {
            let t = ws.tabs[i];
            let active = i == ws.active_tab;
            let x = bar.inset + slot*bar.stride;
            var color = kgpui_theme::palette(ws.theme_mode,t.surface).accent;
            if t.surface == kgpui_theme::SURFACE_DOCUMENT { color = p.blue; }
            if t.surface == kgpui_theme::SURFACE_PDF { color = p.red; }
            if active {
                raster::fill_rect(canvas,x,y+1,bar.stride,FILE_BAR-1,p.panel);
                raster::fill_rect(canvas,x,y,bar.stride,2,color);
            }
            raster::fill_rect(canvas,x+bar.stride-1,y+8,1,FILE_BAR-16,p.bg);
            raster::fill_rounded_rect(canvas,x+12,y+10,12,15,2,color);
            raster::fill_rect(canvas,x+15,y+15,6,1,p.panel);
            raster::fill_rect(canvas,x+15,y+18,5,1,p.panel);
            var label: u8[>..] = [];
            let show_close = bar.stride >= 112 && multiple_files(ws);
            let right_pad = if show_close { if t.dirty { 34 } else { 22 } } else if t.dirty { 24 } else { 10 };
            let end = x + bar.stride - right_pad;
            file_label(canvas,path::base(tab_path(ws,t)),max(16, end-x-31),label);
            raster::draw_text_clipped(canvas,x+31,y+10,label[..],12,if active { p.ink } else { p.body },x,y,end,ws.height);
            if t.dirty {
                let dx = if show_close { x + bar.stride - 28 } else { x + bar.stride - 16 };
                raster::fill_rounded_rect(canvas, dx, y + 14, 7, 7, 3, color);
            }
            if show_close {
                let cx = x + bar.stride - 12;
                let cy = y + 17;
                let xink = if active { p.body } else { p.muted };
                raster::draw_line(canvas, cx - 3, cy - 3, cx + 3, cy + 3, xink);
                raster::draw_line(canvas, cx + 3, cy - 3, cx - 3, cy + 3, xink);
            }
        }
        slot++;
    }
    return true;
}

fn write_file_tabs(ws: const DesktopWorkspace&, out: u8[>..]&) {
    out.append(",\"tabs\":[");
    var count = 0;
    for i in ws.tabs.len {
        let t = ws.tabs[i];
        if !t.open { continue; }
        if count > 0 { out.push(','); }
        let file = tab_path(ws,t);
        format(out,"{\"index\":",i,",\"path\":");
        json::format_string(out,file);
        out.append(",\"name\":");
        json::format_string(out,path::base(file));
        format(out,",\"surface\":\"",surface_name(t.surface),"\",\"dirty\":",t.dirty,
            ",\"undoDepth\":",t.undo_depth,",\"redoDepth\":",t.redo_depth,"}");
        count++;
    }
    format(out,"],\"tabCount\":",count);
}

fn can_navigate_files(ws: const DesktopWorkspace&, t: TabEntry) -> bool {
    return multiple_files(ws) && !t.ime_composing && !t.review.composing && t.md_prompt.kind.len == 0 &&
        t.overlay.active_dialog == ui_dialogs::DIALOG_NONE && !ws.history.open;
}
