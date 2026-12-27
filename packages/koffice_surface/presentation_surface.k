namespace koffice_surface;
import std;
import koffice_raster;
import koffice_raster.shadow;
import kgpui;
import koffice_pptx;
import koffice_grapheme;
import .office_ribbon;
import .slide_rail;
import .slide_sorter;

struct PresentationSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_notes: bool = true,
    notes_focused: bool = false,
    first_slide: i64 = 0,
    drop_slot: i64 = -1,
    can_undo: bool = false,
    can_redo: bool = false,
    local: bool = true,
    has_copy: bool = false,
    english: bool = false,
    zoom_pct: i64 = 90,
    dirty: bool = false,
}

fn slide_card(c: raster::Canvas&, deck: const pptx::PresentationDeck&, idx: i64,
    x: i64, y: i64, w: i64, h: i64, pal: kgpui_theme::Palette) {
    raster::fill_rect(c, x, y, w, h, pal.page_sheet);
    for el in deck.elements {
        if el.slide_index != idx { continue; }
        let ex = x + ((el.x * w) / deck.stage_w) as i64;
        let ey = y + ((el.y * h) / deck.stage_h) as i64;
        let ew = max(8, ((el.w * w) / deck.stage_w) as i64);
        let eh = max(6, ((el.h * h) / deck.stage_h) as i64);
        if el.kind != pptx::ELEM_TEXT && ex >= x && ey >= y {
            raster::fill_rect(c, ex, ey, min(ew, x + w - ex), min(eh, y + h - ey), raster::hex(el.fill_rgb));
        }
        if el.text.len > 0 {
            let left = max(x,ex);
            let top = max(y,ey);
            let right = min(x+w,ex+ew);
            let bottom = min(y+h,ey+eh);
            if left < right && top < bottom {
                slide_text(c,el.text[..],deck.text_runs[el.run_start..el.run_end],w,
                    ex,ey,ew,eh,left,top,right,bottom);
            }
        }
    }
}

fn slide_font_px(size: f64, page_width: i64) -> i64 {
    // The editor scales against a 1000px page, capped at the original size.
    return clamp((size * min(page_width,1000) / 1000.0 + 0.5) as i64,6,144);
}

struct SlideCluster {
    start: i64,
    end: i64,
    width: i64,
    size: i64,
    style: pptx::SlideTextRun,
}

struct SlideLine {
    first: i64,
    end: i64,
    size: i64,
}

fn slide_text(c: raster::Canvas&, text: const u8[:], runs: const pptx::SlideTextRun[:], page_width: i64,
    x: i64, y: i64, width: i64, height: i64, left: i64, top: i64, right: i64, bottom: i64) {
    let inset = (width*3 + 50)/100;
    let available = max(1,width-2*inset);
    var offsets: i64[>..] = [];
    grapheme::offsets(text,offsets);
    var glyphs: SlideCluster[>..] = [];
    var lines: SlideLine[>..] = [];
    var style = pptx::SlideTextRun { .. };
    var run = 0;
    var first = 0;
    var advance = 0;
    var largest = 0;
    var prev = 0;
    for end in offsets {
        if end == 0 { continue; }
        while run < runs.len && prev >= runs[run].end { run++; }
        if run < runs.len { style = runs[run]; }
        let fs = slide_font_px(style.font_px,page_width);
        let cluster = text[prev..end];
        let newline = cluster == "\n" || cluster == "\r" || cluster == "\r\n";
        let dx = if newline { 0 } else { raster::measure_canvas_text(c,cluster,fs) };
        if newline || (advance > 0 && advance + dx > available) {
            lines.push(SlideLine { first: first, end: glyphs.len, size: if largest > 0 { largest } else { fs } });
            first = glyphs.len;
            advance = 0;
            largest = 0;
        }
        if !newline {
            glyphs.push(SlideCluster { start: prev, end: end, width: dx, size: fs, style: style });
            advance += dx;
            largest = max(largest,fs);
        }
        prev = end;
    }
    if first < glyphs.len { lines.push(SlideLine { first: first, end: glyphs.len, size: largest }); }
    var total = 0;
    for line in lines { total += (line.size*6+2)/5; }
    var ty = y + (height-total)/2;
    for line in lines {
        if ty >= bottom { break; }
        var tx = x + inset;
        var i = line.first;
        while i < line.end && tx < right {
            let g = glyphs[i];
            let ink = raster::hex(g.style.rgb);
            raster::draw_text_clipped(c,tx,ty+line.size-g.size,text[g.start..g.end],g.size,
                ink,left,top,right,bottom,g.style.bold,g.style.italic);
            tx += g.width;
            i++;
        }
        ty += (line.size*6+2)/5;
    }
}

struct SlideGeometry {
    gutter: i64,
    left: i64,
    outline: i64,
    width: i64,
    top: i64,
    page_width: i64,
    page_height: i64,
    notes_left: i64,
    notes_top: i64,
    notes_width: i64,
    notes_height: i64,
    notes_visible: bool,
}

// Active page, outline and notes share a logical coordinate system. Keep
// hit testing independent of the pixel density of the attached canvas.
fn slide_geometry(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&) -> SlideGeometry {
    let lo = office_layout(spec.width,spec.height,spec.ribbon_collapsed,kgpui_theme::SURFACE_PRESENTATION);
    let rail = slide_rail_width(spec.width);
    let gutter = if spec.width > 1120 { 28 } else if rail > 0 { 22 } else { 14 };
    let outline = if spec.width > 1120 { 180 } else { 0 };
    let left = rail + gutter;
    let visible = spec.show_notes && lo.workspace.h > 260 && deck.view_mode != pptx::VIEW_SORTER;
    let available = max(1,lo.workspace.h - (if visible { 177 } else { 74 }));
    let width = max(1,spec.width - gutter - left - outline);
    let aspect = if deck.stage_h > 0 && deck.stage_w > 0 { clamp(deck.stage_w / deck.stage_h,0.1,10.0) } else { 16.0/9.0 };
    let cw = max(1,min(width,min((available * aspect + 0.5) as i64,(960 * spec.zoom_pct) / 100)));
    let page_h = cw / aspect;
    // The editor stacks a footer (22px) between two 13px gaps. In the
    // notes panel the 9px title inherits line-height 1.6. Round absolute
    // edges together so the fractional line does not shift the shadow.
    let footer_h = 13+22+13;
    let notes_h = 2+8+9*1.6+5+44+10;
    let notes_w = max(1,min(1050,spec.width-gutter-left));
    let nx = left+max(0,(spec.width-gutter-left-notes_w)/2);
    var ch = max(1,(page_h+0.5) as i64);
    var y = lo.workspace.y+26+(available-ch)/2;
    var ny = 0;
    var nh = 0;
    if visible {
        let top_pad = if rail == 0 { 50 } else { 20 };
        let bottom_pad = if rail == 0 { 12 } else { 14 };
        let room = lo.workspace.h-top_pad-bottom_pad-page_h-footer_h-notes_h;
        let top = lo.workspace.y+top_pad + (if rail == 0 { room } else { room/2.0 });
        let notes_y = top+page_h+footer_h;
        y = max(lo.workspace.y+18,(top+0.5) as i64);
        ch = max(1,((top+page_h+0.5) as i64)-y);
        ny = (notes_y+0.5) as i64;
        nh = ((notes_y+notes_h+0.5) as i64)-ny;
    }
    return SlideGeometry { gutter: gutter, left: left, outline: outline, width: width, top: y,
        page_width: cw, page_height: ch, notes_left: nx, notes_width: notes_w,
        notes_top: ny, notes_height: nh, notes_visible: visible };
}

fn notes_hit(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&, x: i64, y: i64) -> bool {
    let g = slide_geometry(spec,deck);
    return g.notes_visible && x >= g.notes_left && x < g.notes_left+g.notes_width &&
           y >= g.notes_top && y < g.notes_top+g.notes_height;
}

fn slide_panel(c: raster::Canvas&, x: i64, y: i64, w: i64, h: i64, radius: i64,
               line: raster::Rgba, background: raster::Rgba) {
    raster::fill_rounded_rect(c,x,y,w,h,radius,line);
    if w > 2 && h > 2 { raster::fill_rounded_rect(c,x+1,y+1,w-2,h-2,radius-1,background); }
}

fn draw_notes(c: raster::Canvas&, txt: const u8[:], g: SlideGeometry, spec: PresentationSurfaceSpec, pal: kgpui_theme::Palette) {
    let left = g.notes_left+11;
    let top = g.notes_top + 33;
    let right = g.notes_left+g.notes_width-11;
    if txt.len == 0 && !spec.notes_focused {
        raster::draw_text_clipped(c,left,top,if spec.english { "Add speaker notes" } else { "添加演讲者备注" },10,pal.muted,
            left,top,right,top+18);
        return;
    }
    var ends: i64[>..] = [];
    grapheme::offsets(txt,ends);
    var lines: i64[>..] = [];
    lines.push(0);
    var size = 0;
    var prev = 0;
    for end in ends {
        if end == 0 { continue; }
        let cluster = txt[prev..end];
        if cluster == "\n" {
            lines.push(end);
            size = 0;
        } else {
            let advance = raster::measure_canvas_text(c,cluster,12);
            if size > 0 && size+advance >= right-left {
                lines.push(prev);
                size = 0;
            }
            size += advance;
        }
        prev = end;
    }
    let first = if spec.notes_focused { max(0,lines.len-3) } else { 0 };
    for i in min(3,lines.len-first) {
        let start = lines[first+i];
        var end = if first+i+1 == lines.len { txt.len } else { lines[first+i+1] };
        if end > start && txt[end-1] == '\n' { end--; }
        raster::draw_text_clipped(c,left,top+i*15,txt[start..end],12,pal.ink,left,top,right,top+46);
    }
    if spec.notes_focused { raster::fill_rect(c,min(right,left+size),top+15*(lines.len-first-1),1,14,pal.accent); }
}

fn render_presentation_surface(c: raster::Canvas&, spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PRESENTATION);
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, kgpui_theme::SURFACE_PRESENTATION);
    if !raster::init(c, spec.width, spec.height, if pal.dark { raster::hex(0x1A1C24) } else { raster::hex(0xEBEBEC) }) { return false; }
    if deck.stage_w <= 0 || deck.stage_h <= 0 { return false; }
    let wy = lo.workspace.y;
    let wh = lo.workspace.h;
    let sy = lo.status_bar.y;
    let active = deck.active_slide;
    let label = str(if spec.english { "Slide " } else { "幻灯片 " }, min(active + 1, deck.slides.len), " / ", deck.slides.len);
    if deck.view_mode == pptx::VIEW_SORTER {
        let grid = slide_sorter(spec.width,spec.height,spec.ribbon_collapsed,spec.zoom_pct,deck.slides.len,spec.first_slide);
        draw_slide_sorter(c,grid,deck,spec.drop_slot,pal);
    } else {
        let rows = slide_rail(spec.width,spec.height,spec.ribbon_collapsed,deck.slides.len,spec.first_slide);
        let rail = rows.width;
        if rail > 0 {
            let rail_bg = if pal.dark { raster::hex(0x1B1D25) } else { raster::hex(0xF9F9F9) };
            raster::fill_rect(c, 0, wy, rail - 1, wh, rail_bg);
            raster::fill_rect(c, rail-1, wy, 1, wh, pal.line);
            let inset = rows.inset;
            let outer = rail-inset*2-1;
            let ax = inset+30;
            let tw = if rail == 160 { 110 } else { 128 };
            let th = (tw+2)*9/16-2;
            var ty = rows.top;
            for n in (rows.end-rows.start) {
                let si = rows.start+n;
                if si == active {
                    raster::fill_rounded_rect(c,inset,ty,outer,rows.stride-2,10,pal.ink);
                    raster::fill_rounded_rect(c,inset+2,ty+2,outer-4,rows.stride-6,8,pal.panel);
                    raster::fill_rounded_rect(c,inset+4,ty+4,outer-8,rows.stride-10,6,pal.ink);
                    raster::fill_rounded_rect(c,inset+6,ty+6,outer-12,rows.stride-14,5,pal.panel_strong);
                }
                ribbon_caption(c,inset+15,ty+12,str(si+1),12,pal.muted);
                raster::box_shadow_clipped(c,ax,ty+10,tw+2,th+2,0,3,9,raster::rgba(25,31,45,20),0,wy,rail-1,sy);
                raster::fill_rounded_rect(c,ax,ty+10,tw+2,th+2,3,pal.line);
                slide_card(c,deck,si,ax+1,ty+11,tw,th,pal);
                ty += rows.stride;
            }
            if spec.drop_slot >= rows.start && spec.drop_slot <= rows.end {
                let line = min(sy-3,rows.top+(spec.drop_slot-rows.start)*rows.stride-2);
                raster::fill_rect(c,inset,line,outer,3,pal.accent);
            }
            if rows.add_top >= 0 {
                raster::stroke_rect(c,inset+26,rows.add_top,outer-31,34,1,pal.line_strong);
                ribbon_caption(c,rail/2+10,rows.add_top+10,if spec.english { "+ New Slide" } else { "+  添加幻灯片" },10,pal.muted);
            }
        }
        let g = slide_geometry(spec,deck);
        let left = g.left;
        let outline = g.outline;
        let x = left + outline;
        let width = g.width;
        let cw = g.page_width;
        let ch = g.page_height;
        let y = g.top;
        let notes = g.notes_visible;
        if rail == 0 {
            raster::fill_rounded_rect(c,8,wy+8,74,32,8,pal.line_strong);
            raster::fill_rounded_rect(c,9,wy+9,72,30,7,pal.panel);
            raster::stroke_rect(c,19,wy+22,12,9,1,pal.ink);
            raster::fill_rect(c,19,wy+19,12,1,pal.ink);
            raster::fill_rect(c,21,wy+16,8,1,pal.ink);
            let selected = str(if spec.english { "Slide " } else { "幻灯片 " },min(active+1,deck.slides.len));
            raster::draw_text_clipped(c,38,wy+16,selected[..],10,pal.ink,38,wy+10,80,wy+39);
        }
        if outline > 0 {
            slide_panel(c,left,y,outline-12,ch,6,pal.line,pal.panel);
            var oy = y + 15;
            for el in deck.elements {
                if el.slide_index != active || el.text.len == 0 { continue; }
                if oy + 16 > y + ch { break; }
                raster::draw_text(c, left + 12, oy, "TEXT", 9, pal.muted);
                raster::draw_text_clipped(c, left + 42, oy, el.text[..], 11, pal.ink, left, oy, x - 16, oy + 18);
                oy += 26;
            }
        }
        let slide_x = x + (width - cw) / 2;
        raster::draw_text(c,left,y+ch+13,label[..],9,pal.muted);
        if y+ch+34 < sy && spec.width-left > 228 {
            var objects = 0;
            for el in deck.elements { if el.slide_index == active { objects++; } }
            let dimensions = str(slide_inches(deck.stage_w)[..]," × ",slide_inches(deck.stage_h)[..]);
            let tx = spec.width-g.gutter-raster::measure_canvas_text(c,dimensions[..],9);
            let amount = str(objects);
            let ow = 28+raster::measure_canvas_text(c,amount[..],11);
            let ox = tx-ow-9;
            if ox > left+raster::measure_canvas_text(c,label[..],10)+8 {
                raster::draw_text(c,tx,y+ch+15,dimensions[..],9,pal.muted);
                raster::fill_rounded_rect(c,ox,y+ch+13,ow,22,5,pal.line);
                raster::fill_rounded_rect(c,ox+1,y+ch+14,ow-2,20,4,pal.panel);
                raster::draw_text(c,ox+21,y+ch+16,amount[..],11,pal.muted);
                let mid = y+ch+23;
                for shift in 3 {
                    raster::draw_line(c,ox+7,mid+shift*2-1,ox+12,mid+shift*2+1,pal.muted);
                    raster::draw_line(c,ox+12,mid+shift*2+1,ox+17,mid+shift*2-1,pal.muted);
                }
                raster::draw_line(c,ox+7,mid-1,ox+12,mid-4,pal.muted);
                raster::draw_line(c,ox+12,mid-4,ox+17,mid-1,pal.muted);
            }
        }
        if notes {
            let ny = g.notes_top;
            raster::box_shadow_clipped(c, g.notes_left, ny, g.notes_width, g.notes_height, 0, 5, 18,
                raster::rgba(23, 28, 42, 15), rail, wy, spec.width, sy);
            slide_panel(c,g.notes_left,ny,g.notes_width,g.notes_height,8,
                if spec.notes_focused { pal.accent } else { pal.line },pal.panel);
            raster::draw_text(c, g.notes_left + 11, ny + 9, if spec.english { "Speaker Notes" } else { "演讲者备注" }, 9, pal.muted);
            if active >= 0 && active < deck.slides.len {
                draw_notes(c,deck.slides[active].notes[..],g,spec,pal);
            }
        }
        // The positioned canvas casts across the outline and the top edge of the notes.
        raster::box_shadow_clipped(c, slide_x, y, cw, ch, 0, 18, 46,
            raster::rgba(23, 28, 42, 46), rail, wy, spec.width, sy);
        slide_card(c, deck, active, slide_x, y, cw, ch, pal);
    }
    let editable = spec.local && deck.slides.len > 0;
    let removable = editable && deck.slides.len > 1;
    let enabled: bool[8] = [spec.can_undo,spec.can_redo,true,editable,removable,editable,removable,editable && spec.has_copy];
    draw_office_ribbon(c,spec.width,kgpui_theme::SURFACE_PRESENTATION,spec.theme_mode,spec.ribbon_collapsed,spec.english,enabled);
    raster::fill_rect(c,0,sy,spec.width,lo.status_bar.h,pal.panel);
    raster::fill_rect(c,0,sy,spec.width,1,pal.line);
    let normal = slide_mode_center(spec.width);
    let sorter = deck.view_mode == pptx::VIEW_SORTER;
    let left_label = if spec.width <= 640 { 8 } else { 12 };
    raster::draw_text_clipped(c,left_label,sy+6,label[..],12,pal.muted,left_label,sy,normal-16,spec.height);
    let tx = left_label+raster::measure_canvas_text(c,label[..],12)+14;
    let noted = active >= 0 && active < deck.slides.len && deck.slides[active].notes.len > 0;
    let notes = if spec.english { if noted { "Speaker notes added" } else { "No speaker notes" } }
                else { if noted { "已添加演讲者备注" } else { "无演讲者备注" } };
    var next = tx;
    let nw = raster::measure_canvas_text(c,notes,12);
    if spec.width > 640 && tx+nw+16 < normal {
        raster::draw_text(c,tx,sy+6,notes,12,pal.muted);
        next += nw+14;
    }
    if spec.dirty {
        let pending = if spec.english { "Unsaved changes" } else { "未保存" };
        if next+raster::measure_canvas_text(c,pending,12)+16 < normal {
            raster::draw_text(c,next,sy+6,pending,12,pal.muted);
        } else { raster::fill_rounded_rect(c,normal-24,sy+11,6,6,3,pal.accent); }
    }
    let selected = if sorter { normal+27 } else { normal };
    raster::fill_rounded_rect(c,selected-12,sy+3,24,22,4,pal.panel_strong);
    let color = if sorter { pal.muted } else { pal.ink };
    raster::stroke_rect(c,normal-6,sy+9,12,10,1,color);
    raster::fill_rect(c,normal-5,sy+12,10,1,color);
    raster::fill_rect(c,normal-2,sy+12,1,6,color);
    let grid_color = if sorter { pal.ink } else { pal.muted };
    raster::stroke_rect(c,normal+22,sy+9,11,11,1,grid_color);
    raster::fill_rect(c,normal+27,sy+9,1,11,grid_color);
    raster::fill_rect(c,normal+22,sy+14,11,1,grid_color);
    draw_status_zoom(c,spec.width,sy,spec.zoom_pct,pal,pal.accent,spec.width <= 640);
    return true;
}

// The slide importer converts EMU to 96-dpi logical units.
fn slide_inches(units: f64) -> u8[>..] {
    let hundredths = (units*100.0/96.0+0.5) as i64;
    return str(hundredths/100,".",if hundredths%100 < 10 { "0" } else { "" },hundredths%100);
}
