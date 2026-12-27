namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;
import koffice_markdown;
import .review_panel;
import koffice_grapheme;

// A link draft lives in its tab, independently of the source and its undo stack.
struct MarkdownPrompt {
    kind: u8[..12] = "",
    label: ReviewInput = ReviewInput { .. },
    url: ReviewInput = ReviewInput { .. },
    on_url: bool = true,
    invalid: bool = false,
    select_all: bool = true,
}

fn md_prompt_frame(w: i64, h: i64) -> i64, i64, i64 {
    let width = min(416,w-24);
    return (w-width)/2,(h-218)/2,width;
}

fn md_prompt_render(c: raster::Canvas&, width: i64, height: i64, p: MarkdownPrompt, pal: kgpui_theme::Palette, en: bool) {
    let x,y,w = md_prompt_frame(width,height);
    raster::fill_rounded_rect(c,x,y,w,218,10,pal.panel);
    raster::stroke_rect(c,x,y,w,218,1,pal.line_strong);
    let title = if p.kind[..] == "image" { if en { "Insert image" } else { "插入图片" } }
        else { if en { "Link" } else { "链接" } };
    raster::draw_text(c,x+18,y+15,title,16,pal.ink);
    raster::draw_text(c,x+w-32,y+14,"×",16,pal.body);
    for i in 2 {
        let row = y+50+i*46;
        let active = (i == 1) == p.on_url;
        let field = if i == 1 { p.url } else { p.label };
        let text = str(field.draft[..],field.preedit[..]);
        raster::draw_text(c,x+16,row+7,if i == 1 { "URL" } else if en { "Text" } else { "文字" },13,pal.body);
        raster::fill_rect(c,x+66,row,w-84,32,if active && p.select_all { pal.panel_strong } else { pal.bg });
        raster::stroke_rect(c,x+66,row,w-84,32,1,if active { pal.blue } else { pal.line_strong });
        raster::draw_text_clipped(c,x+72,row+7,text[..],14,pal.ink,x+70,row,x+w-23,row+32);
    }
    if p.invalid { raster::draw_text(c,x+16,y+139,if en { "Invalid link or text" } else { "请检查地址和文字" },13,pal.red); }
    raster::draw_text(c,x+w-158,y+179,if en { "Cancel" } else { "取消" },14,pal.body);
    raster::fill_rounded_rect(c,x+w-90,y+170,72,34,6,pal.panel_strong);
    raster::draw_text(c,x+w-72,y+179,if en { "Apply" } else { "确定" },14,pal.ink);
}

// 0 keeps the dialog open, 1 cancels, 2 requests validation and a single edit.
fn md_prompt_event(p: MarkdownPrompt&, ev: const kgpui_input::UiEvent&, width: i64, height: i64) -> i64 {
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        let x,y,w = md_prompt_frame(width,height);
        let dx = ev.x-x;
        let dy = ev.y-y;
        if dx < 0 || dx >= w { return 0; }
        if dy >= 6 && dy <= 36 && dx >= w-44 { return 1; }
        if dy >= 170 && dy <= 204 {
            if dx >= w-90 && dx < w-18 { return 2; }
            if dx >= w-172 && dx < w-96 { return 1; }
        }
        if dy >= 50 && dy < 128 { p.on_url = dy >= 92; p.select_all = true; }
        return 0;
    }
    var field = if p.on_url { p.url } else { p.label };
    if ev.kind == kgpui_input::EVT_KEY_DOWN {
        let key = ev.key[..];
        if field.composing { return 0; }
        if key == "Escape" { return 1; }
        if key == "Enter" { return 2; }
        if key == "Tab" { p.on_url = !p.on_url; p.select_all = true; return 0; }
        if (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0 && (key == "A" || key == "a") {
            p.select_all = true; return 0;
        }
        if key != "Backspace" { return 0; }
        if p.select_all { field.draft.clear(); field.invalid = false; } else { review_backspace(field); }
        p.select_all = false;
    } else if ev.kind == kgpui_input::EVT_IME_CANCEL {
        field.composing = false;
        field.preedit.clear();
    } else if ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT ||
              ev.kind == kgpui_input::EVT_IME_PREEDIT {
        let marking = ev.kind == kgpui_input::EVT_IME_PREEDIT;
        if !marking && p.select_all { field.draft.clear(); p.select_all = false; }
        review_insert(field,ev.text[..],marking);
    } else { return 0; }
    if p.on_url { p.url = field; } else { p.label = field; }
    p.invalid = field.invalid || (p.url.draft.len > 0 && !markdown::validate_url(p.url.draft[..]));
    return 0;
}

fn md_toolbar_left(i: i64) -> i64 {
    let starts: i64[18] = [200,232,264,296,339,371,403,435,478,508,538,568,611,643,675,707,739,771];
    return starts[i];
}

fn md_toolbar_command(x: i64, y: i64, width: i64, en: bool) -> const u8[:] {
    if y < 4 || y >= 34 { return ""; }
    let right = md_mode_edge(width,0,en)-6;
    let ops: const u8[:][18] = ["bold","italic","strike","code","bullet","ordered","task","quote",
        "align-left","align-center","align-right","align-justify","link","link-remove","image","code_block","hr","table"];
    for i in ops.len {
        let left = md_toolbar_left(i);
        if x >= left && x < left+30 && left+30 <= right { return ops[i]; }
    }
    return "";
}

struct MarkdownSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    edit_mode: i64 = markdown::MODE_SPLIT,
    split_ratio_pct: i64 = 50,
    ribbon_collapsed: bool = false,
    anchor: i64 = -1,
    head: i64 = -1,
}

// Right-aligned segmented mode control shared by hit testing and drawing.
fn md_mode_edge(w: i64, i: i64, english: bool) -> i64 {
    let zh: i64[4] = [176,113,62,11];
    let en: i64[4] = [192,131,63,11];
    return w - (if english { en[i] } else { zh[i] });
}

fn markdown_mode_at_locale(x: i64, y: i64, w: i64, english: bool) -> i64 {
    if y >= 7 && y < 30 {
        for i in 3 {
            if x >= md_mode_edge(w,i,english) && x < md_mode_edge(w,i+1,english) { return i; }
        }
    }
    return -1;
}

fn markdown_mode_at(x: i64, y: i64, w: i64) -> i64 {
    return markdown_mode_at_locale(x,y,w,false);
}

fn md_toolbar(c: raster::Canvas&, spec: MarkdownSurfaceSpec, doc: const markdown::MdDocument&, english: bool, pal: kgpui_theme::Palette) {
    let w = spec.width;
    raster::fill_rect(c,0,37,w,1,pal.line);
    let left = md_mode_edge(w,0,english);
    let zh: const u8[:][3] = ["可视化","源码","分屏"];
    let en: const u8[:][3] = ["Visual","Source","Split"];
    raster::fill_rounded_rect(c,left-3,5,w-left-5,28,8,pal.panel_soft);
    for i in 3 {
        let x = md_mode_edge(w,i,english);
        let width = md_mode_edge(w,i+1,english)-x;
        let label = if english { en[i] } else { zh[i] };
        let selected = spec.edit_mode == i;
        if selected { raster::fill_rounded_rect(c,x,8,width,22,6,pal.panel); }
        let tw = raster::measure_canvas_text(c,label,12);
        raster::draw_text(c,x+(width-tw)/2,10,label,12,if selected {pal.ink} else {pal.muted});
    }
    let right = left - 6;
    if right < 72 { return; }
    raster::draw_icon(c,raster::ICON_UNDO,16,12,14,pal.muted);
    raster::draw_icon(c,raster::ICON_REDO,48,12,14,pal.muted);
    let divs: i64[5] = [76,193,332,471,604];
    for dx in divs {
        if dx < right { raster::fill_rect(c,dx,11,1,16,pal.line); }
    }
    if right < 130 { return; }
    let heading = doc.blocks.len > 0 && doc.blocks[0].kind == markdown::BLOCK_HEADING;
    let label = if heading { if english { "Heading " } else { "标题 " } } else { if english { "Paragraph" } else { "正文" } };
    raster::fill_rounded_rect(c,83,5,min(104,right-83),28,7,pal.panel_soft);
    let lw = raster::draw_text_clipped(c,92,12,label,12,pal.ink,83,5,right,33);
    if heading {
        let num = str(doc.blocks[0].level);
        raster::draw_text_clipped(c,92+lw,12,num[..],12,pal.ink,83,5,right,33);
    }
    if right >= 187 {
        raster::draw_line(c,169,17,172,20,pal.muted);
        raster::draw_line(c,172,20,175,17,pal.muted);
    }
    let labels: const u8[:][18] = ["B","I","S","</>","•","1","✓","”","","","","","∞","⊘","▧","</>","—",""];
    for i in labels.len {
        let x = md_toolbar_left(i);
        if x+30 > right { break; }
        if i == 17 {
            raster::draw_icon(c,raster::ICON_TABLE,x+8,12,14,pal.body);
        } else if i >= 8 && i <= 11 {
            if i == 8 { raster::fill_rounded_rect(c,x,4,30,30,6,pal.panel_strong); }
            for j in 3 {
                let n = if j == 1 && i != 11 { 8 } else { 12 };
                let sx = x+9+(i-8)*(12-n)/2;
                raster::fill_rect(c,sx,13+5*j,n,1,pal.body);
            }
        } else {
            let tx = if i >= 4 && i <= 6 { x+7 } else { x+(30-raster::measure_canvas_text(c,labels[i],13))/2 };
            let col = if i==13 {pal.muted} else {pal.body};
            raster::draw_text(c,tx,12,labels[i],13,col);
            if i >= 4 && i <= 6 {
                for j in 3 { raster::fill_rect(c,x+15,13+5*j,8,1,col); }
            }
            if i == 2 { raster::fill_rect(c,x+9,18,12,1,col); }
        }
    }
}

// Walk actual source bytes so markers, indentation and blank lines survive.
fn md_lines(c: raster::Canvas&, source: const u8[:], x: i64, top: i64, end_x: i64, bottom: i64, ink: raster::Rgba,
            anchor: i64 = -1, head: i64 = -1, dark: bool = false, hit_x: i64 = -1, hit_y: i64 = -1, measure_only: bool = false) -> i64 {
    let hit = hit_y >= 0;
    let lo = min(anchor,head);
    let hi = max(anchor,head);
    var i = 0;
    var line = 0;
    // 0.6em cells. Keep fractional advances until rasterizing each glyph.
    var tenths = 0;
    var y = top;
    while i < source.len && y < bottom {
        let first = i;
        let b = source[i];
        i++;
        if b == '\r' { continue; }
        if b == '\n' {
            if hit && hit_y < y+24 { return first; }
            if !hit && head == first { raster::fill_rect(c,x+tenths/10,y,1,20,ink); }
            line++;
            y = top + (line*288+5)/10;
            tenths = 0;
            continue;
        }
        while i < source.len && (source[i] & 192) == 128 { i++; }
        let advance = if b == '\t' {192-tenths%192} else if i-first >= 3 {160} else {96};
        if tenths+advance > (end_x-x)*10 && tenths > 0 {
            if hit && hit_y < y+24 { return first; }
            line++;
            y = top + (line*288+5)/10;
            tenths = 0;
        }
        if hit {
            if hit_y < y+24 && hit_x < x+(tenths+advance/2)/10 { return first; }
            tenths += advance;
            continue;
        }
        if measure_only { tenths += advance; continue; }
        if first >= lo && first < hi {
            raster::fill_rect(c,x+tenths/10,y,(advance+9)/10,20,if dark { raster::hex(0x26446A) } else { raster::hex(0xC6E1FF) });
        }
        if first == head { raster::fill_rect(c,x+tenths/10,y,1,20,ink); }
        if b != '\t' {
            let glyph_w = raster::measure_canvas_text(c,source[first..i],16);
            let px = x + (tenths + (advance-10*glyph_w)/2 + 5)/10;
            raster::draw_text_clipped(c,px,y,source[first..i],16,ink,x,top,end_x,bottom);
        }
        tenths += advance;
    }
    if hit { return i; }
    if head == source.len && y < bottom { raster::fill_rect(c,x+tenths/10,y,1,20,ink); }
    return y+29;
}

// Use the same layout walk for painting and pointer input. Positions are
// original source bytes until the workspace converts them to UTF-16.
struct MarkdownPreview {
    x: i64 = -1,
    y: i64 = -1,
    caret: i64 = -1,
    anchor: i64 = -1,
    task: i64 = -1,
    cell: i64 = -1,
    end: i64 = -1,
    inset: i64 = 0,
}

fn md_table(c: raster::Canvas&, data: const u8[:], base: i64, x: i64, top: i64, w: i64,
            bottom: i64, pal: kgpui_theme::Palette, point: MarkdownPreview&) -> i64 {
    var cell = markdown::TableCell { .. };
    var y = top;
    while markdown::next_cell(data,cell) {
        y = top+cell.row*48;
        if y >= bottom || (point.y >= 0 && point.y < y) { break; }
        let x0 = x+w*cell.col/cell.columns;
        let x1 = x+w*(cell.col+1)/cell.columns;
        let text = data[cell.first..cell.last];
        if point.y >= 0 {
            if point.y >= y+48 || point.x < x0 || point.x >= x1 { continue; }
            point.cell = base+cell.first;
            point.end = base+cell.last;
            point.inset = x0+13;
            break;
        }
        if cell.col == 0 {
            if cell.row == 0 { raster::fill_rect(c,x,y,w,48,if pal.dark {raster::hex(0x1d1f27)} else {raster::hex(0xf7f7f7)}); }
            raster::stroke_rect(c,x,y,w,49,1,pal.line_strong);
        } else { raster::fill_rect(c,x0,y,1,48,pal.line); }
        if point.anchor >= 0 && point.caret >= 0 && point.anchor != point.caret {
            let lo = max(cell.first,min(point.anchor,point.caret)-base);
            let hi = min(cell.last,max(point.anchor,point.caret)-base);
            if hi > lo {
                let left = x0+13+raster::measure_canvas_text(c,data[cell.first..lo],16);
                let right = min(x1-2,x0+13+raster::measure_canvas_text(c,data[cell.first..hi],16));
                if right > left {
                    raster::fill_rect(c,left,y+14,right-left,20,if pal.dark { raster::hex(0x26446A) } else { raster::hex(0xC6E1FF) });
                }
            }
        }
        raster::draw_text_clipped(c,x0+13,y+15,text,16,pal.ink,x0,y,x1-2,bottom);
        if point.caret >= base+cell.first && point.caret < base+cell.next_col {
            let px = x0+13+raster::measure_canvas_text(c,data[cell.first..point.caret-base],16);
            if px < x1-1 { raster::fill_rect(c,px,y+14,1,20,pal.ink); }
        }
    }
    return y+48+22;
}

fn md_preview(c: raster::Canvas&, doc: const markdown::MdDocument&, mode: i64, ratio: i64, width: i64,
              bottom: i64, pal: kgpui_theme::Palette, point: MarkdownPreview&) {
    var top = 94;
    var pane = width-11;
    var left = 0;
    var gap = if width <= 640 {24} else {clamp(width*7/100,42,86)};
    if mode == markdown::MODE_SPLIT {
        let src,right,split = markdown::compute_split_panes(width,ratio);
        if !split { return; }
        top = 110;
        left = src+markdown::SPLIT_SPLITTER_W;
        pane = right-11;
        gap = clamp((width*4+50)/100,28,52);
    }
    let rw = min(760,pane);
    let x = left+(pane-rw)/2+gap;
    let w = rw-gap*2;
    let hit = point.y >= 0;
    if hit && (point.x < x || point.x >= x+w || point.y < top || point.y >= bottom) { return; }
    var y = top;
    for blk in doc.blocks {
        if y >= bottom || (hit && point.y < y) { break; }
        let s = doc.text_pool[blk.text_off..blk.text_off+blk.text_len];
        if blk.kind == markdown::BLOCK_HEADING {
            let size = if blk.level == 1 {30} else if blk.level == 2 {23} else if blk.level == 3 {19} else {16};
            if !hit {
                raster::draw_text_clipped(c,x,y-1,s,size,pal.ink,x,y,x+w,bottom);
                raster::draw_text_clipped(c,x+1,y-1,s,size,pal.ink,x,y,x+w,bottom);
            }
            y += size*19/10;
        } else if blk.kind == markdown::BLOCK_TASK {
            if hit {
                if point.x < x+20 && point.y >= y+4 && point.y < y+24 {
                    point.task = blk.source_offset;
                    return;
                }
            } else {
                raster::fill_rounded_rect(c,x+1,y+6,16,16,4,if blk.checked {pal.ink} else {pal.line_strong});
                if blk.checked {
                    for dy in 2 {
                        raster::draw_line(c,x+5,y+14+dy,x+8,y+17+dy,pal.panel);
                        raster::draw_line(c,x+8,y+17+dy,x+13,y+11+dy,pal.panel);
                    }
                } else { raster::fill_rounded_rect(c,x+2,y+7,14,14,3,pal.panel); }
                raster::draw_text_clipped(c,x+26,y+5,s,16,if blk.checked {pal.muted} else {pal.ink},x,y,x+w,bottom);
            }
            y+=34;
        } else if blk.kind == markdown::BLOCK_TABLE {
            y = md_table(c,s,blk.source_offset,x,y+20,w,bottom,pal,point);
            if point.cell >= 0 { return; }
        } else if blk.kind == markdown::BLOCK_HR {
            if !hit { raster::fill_rect(c,x,y+12,w,1,pal.line_strong); }
            y+=32;
        } else if blk.kind == markdown::BLOCK_CODE {
            y=md_lines(c,s,x,y+6,x+w,bottom,pal.ink,-1,-1,false,-1,-1,hit)+12;
        } else {
            if !hit {
                let indent = if blk.kind == markdown::BLOCK_PARAGRAPH {0} else {26};
                if blk.kind == markdown::BLOCK_QUOTE { raster::fill_rect(c,x,y,3,28,pal.line_strong); }
                if blk.kind == markdown::BLOCK_BULLET { raster::draw_text(c,x+6,y+5,"•",16,pal.ink); }
                if blk.kind == markdown::BLOCK_ORDERED {
                    let num = str(blk.level,".");
                    raster::draw_text(c,x,y+5,num[..],16,pal.ink);
                }
                raster::draw_text_clipped(c,x+indent,y+5,s,16,pal.ink,x,y,x+w,bottom);
            }
            y+=42;
        }
    }
}

fn md_preview_hit(canvas: const raster::Canvas&, doc: const markdown::MdDocument&, source: const u8[:],
                  mode: i64, ratio: i64, width: i64,
                  height: i64, x: i64, y: i64) -> MarkdownPreview {
    var point = MarkdownPreview { x: x, y: y, .. };
    if mode == markdown::MODE_SOURCE || y < 0 { return point; }
    var empty = raster::Canvas { .. };
    md_preview(empty,doc,mode,ratio,width,height,kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_MARKDOWN),point);
    if mode == markdown::MODE_VISUAL && point.cell >= 0 && point.end <= source.len {
        let text = source[point.cell..point.end];
        var offsets: i64[>..] = [];
        markdown::cell_offsets(text,offsets);
        var px = point.inset;
        let start = point.cell;
        for i in offsets.len-1 {
            let advance = raster::measure_canvas_text(canvas,text[offsets[i]..offsets[i+1]],16);
            if x < px+advance/2 { break; }
            point.cell = start+offsets[i+1];
            px += advance;
        }
    }
    return point;
}

fn render_markdown_source(c: raster::Canvas&, spec: MarkdownSurfaceSpec, doc: const markdown::MdDocument&, source: const u8[:], english: bool) -> bool {
    var pal = kgpui_theme::palette(spec.theme_mode,kgpui_theme::SURFACE_MARKDOWN);
    if !pal.dark {
        pal.line = raster::hex(0xececec);
        pal.line_strong = raster::hex(0xe5e5e5);
    }
    let w = spec.width;
    let h = spec.height;
    if !raster::init(c,w,h,pal.panel) { return false; }
    md_toolbar(c,spec,doc,english,pal);
    let anchor = grapheme::utf16_to_byte_offset(source,spec.anchor);
    let head = grapheme::utf16_to_byte_offset(source,spec.head);
    var point = MarkdownPreview { caret: if spec.edit_mode == markdown::MODE_VISUAL { head } else { -1 }, anchor: anchor, .. };
    if spec.edit_mode == markdown::MODE_SPLIT {
        let left,right,split = markdown::compute_split_panes(w,spec.split_ratio_pct);
        if w <= 640 || !split {
            raster::stroke_rect(c,12,44,max(1,(w-28)/2),44,1,pal.line_strong);
            raster::draw_text(c,w/4-15,58,if english {"Source"} else {"源码"},13,pal.ink);
            raster::draw_text(c,w*3/4-15,58,if english {"Preview"} else {"预览"},13,pal.muted);
            raster::fill_rect(c,0,93,w,1,pal.line);
            md_lines(c,source,20,128,w-20,h,pal.ink,anchor,head,pal.dark);
        } else {
            let rx = left+markdown::SPLIT_SPLITTER_W;
            // Aster reserves 11 CSS pixels in each scrollable pane.
            raster::fill_rect(c,left+3,38,1,h-38,if pal.dark {raster::hex(0x282a34)} else {raster::hex(0xf2f2f2)});
            raster::fill_rect(c,0,67,left-11,1,pal.line);
            raster::fill_rect(c,rx,67,right-11,1,pal.line);
            raster::draw_text(c,16,46,if english {"Source"} else {"源码"},12,pal.muted);
            raster::draw_text(c,rx+16,46,if english {"Preview"} else {"预览"},12,pal.muted);
            let inset = clamp((w*35+500)/1000,24,46);
            md_lines(c,source,inset,102,left-11-inset,h,pal.ink,anchor,head,pal.dark);
            md_preview(c,doc,spec.edit_mode,spec.split_ratio_pct,w,h,pal,point);
        }
    } else if spec.edit_mode == markdown::MODE_SOURCE {
        let inset = clamp(w/20,28,72);
        md_lines(c,source,inset,82,w-inset-11,h,pal.ink,anchor,head,pal.dark);
    } else {
        md_preview(c,doc,spec.edit_mode,spec.split_ratio_pct,w,h,pal,point);
    }
    return true;
}

fn render_markdown_surface(c: raster::Canvas&, spec: MarkdownSurfaceSpec, doc: const markdown::MdDocument&) -> bool {
    var canonical: u8[>..] = [];
    markdown::serialize(doc,canonical);
    return render_markdown_source(c,spec,doc,canonical[..],false);
}

fn md_source_hit(source: const u8[:], mode: i64, ratio: i64, w: i64, h: i64, x: i64, y: i64) -> i64 {
    if mode == markdown::MODE_VISUAL || y >= h || x < 0 || x >= w { return -1; }
    let left,_,split = markdown::compute_split_panes(w,ratio);
    let solo = mode == markdown::MODE_SOURCE;
    let inset = if solo { clamp(w/20,28,72) } else if !split { 20 } else { clamp((w*35+500)/1000,24,46) };
    let top = if solo { 82 } else if !split { 128 } else { 102 };
    let limit = if solo { w-inset-11 } else if !split { w-20 } else { left-11-inset };
    if y < top-8 || (!solo && split && x >= left) { return -1; }
    var empty = raster::Canvas { .. };
    let pos = md_lines(empty,source,inset,top,limit,h,raster::hex(0),-1,-1,false,x,y);
    return grapheme::utf16_len(source[..pos]);
}
