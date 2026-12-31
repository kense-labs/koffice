// Project a presentation tab and replay its package-level edits in history order.
namespace koffice_workspace;
import std;
import koffice_collab;
import koffice_docx;
import koffice_formula;
import koffice_grapheme;
import koffice_markdown;
import koffice_opc;
import koffice_pdf;
import koffice_pptx;
import koffice_xlsx;
import kgpui;
import koffice_ui;
import .slide_rail;
import .slide_sorter;
import .presentation_surface;

struct SlideCopy {
    start: i64 = 0,
    end: i64 = 0,
}

// Load slides from a PPTX OPC archive into PresentationDeck.
fn load_pptx_into_deck(raw: const u8[:], deck: pptx::PresentationDeck&) -> bool {
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return false; }
    return read_slides(book,deck);
}

fn read_slides(book: const opc::Book&, deck: pptx::PresentationDeck&) -> bool {
    if !slide_import::load(book,deck) || !slide_notes::load(book,deck) { return false; }
    deck.dirty = false;
    return true;
}

fn reveal_slide(t: TabEntry&, deck: pptx::PresentationDeck&, width: i64, height: i64) {
    deck.view_mode = t.slide_view;
    if t.slide_view == pptx::VIEW_SORTER {
        let grid = koffice_surface::slide_sorter(width,height,t.ribbon.collapsed,t.zoom_pct,deck.slides.len,t.first_slide,deck.active_slide);
        t.first_slide = grid.start;
    } else {
        let rail = koffice_surface::slide_rail(width,height,t.ribbon.collapsed,deck.slides.len,t.first_slide,deck.active_slide);
        t.first_slide = rail.start;
    }
    t.slide_press = -1;
    t.slide_drop = -1;
}

fn select_slide(t: TabEntry&, deck: pptx::PresentationDeck&, index: i64, width: i64, height: i64) {
    deck.play_started = -1;
    deck.active_slide = index;
    t.active_page = index;
    t.notes_focused = false;
    reveal_slide(t,deck,width,height);
}

fn slide_order_edit(kind: i64) -> bool {
    return kind == EDIT_DUPLICATE_SLIDE || kind == EDIT_DELETE_SLIDE || kind == EDIT_MOVE_SLIDE || kind == EDIT_PASTE_SLIDE;
}

fn write_slide_order(ws: const DesktopWorkspace&, book: opc::Book&, ed: Edit) -> bool {
    let command = if ed.kind == EDIT_DUPLICATE_SLIDE || ed.kind == EDIT_PASTE_SLIDE { "copy" } else if ed.kind == EDIT_DELETE_SLIDE { "remove" } else { "move" };
    let source = str("/slide[",ed.row+1,"]");
    let placement = ooxml_rich::BlockPosition { index: if ed.kind == EDIT_MOVE_SLIDE { ed.col } else { -1 }, .. };
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    var changed = false;
    let clip = ws.slide_copies[ed.slide_copy.start..ed.slide_copy.end];
    return slide_arrange::edit(book,command,source[..],"",placement,"",first,second,changed,true,clip).len == 0 && changed;
}

fn stage_to_emu(units: i64) -> i64
    requires valid: units >= 0 && units <= 10000
    ensures bounded: result >= 0 && result <= 95250000
{
    return units * 9525;
}

fn parse_i64_csv(raw: const u8[:], out: i64[4]&) -> bool {
    var idx = 0;
    var pos = 0;
    while pos < raw.len && idx < 4 {
        var neg = false;
        if raw[pos] == '-' { neg = true; pos++; }
        var val: i64 = 0;
        var digits = 0;
        while pos < raw.len && raw[pos] >= '0' && raw[pos] <= '9' {
            if val < 1000000 { val = val * 10 + (raw[pos] - '0'); }
            digits++;
            pos++;
        }
        if digits == 0 { return false; }
        out[idx] = if neg { -val } else { val };
        idx++;
        if pos < raw.len && raw[pos] == ',' { pos++; }
    }
    return idx == 4;
}

fn patch_slide_shape_geom(book: opc::Book&, page: i64, elem_ordinal: i64, csv: const u8[:]) -> bool {
    var vals: i64[4] = [0; 4];
    if !parse_i64_csv(csv, vals) { return false; }
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) || page < 0 || page >= sl.items.len { return false; }
    let key = ooxml::sheet_part(sl, page);
    let src = opc::read(book, key);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "sp", 4, shapes) || elem_ordinal < 0 || elem_ordinal >= shapes.len { return false; }
    let sp = shapes[elem_ordinal];
    let sub = src[sp.start..sp.end];
    var xfrms: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(sub, "xfrm", 3, xfrms) || xfrms.len == 0 { return false; }
    let xf = xfrms[0];
    let x_emu = stage_to_emu(clamp(vals[0], 0, 10000));
    let y_emu = stage_to_emu(clamp(vals[1], 0, 10000));
    let w_emu = stage_to_emu(clamp(vals[2], 12, 10000));
    let h_emu = stage_to_emu(clamp(vals[3], 12, 10000));
    var out: u8[>..] = [];
    out.append(src[..sp.start + xf.start]);
    format(out, "<a:xfrm><a:off x=\"", x_emu, "\" y=\"", y_emu, "\"/><a:ext cx=\"", w_emu, "\" cy=\"", h_emu, "\"/></a:xfrm>");
    out.append(src[sp.start + xf.end..]);
    return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
}

fn xml_escape_into(text: const u8[:], out: u8[>..]&) {
    for ch in text {
        if ch == '&' { out.append("&amp;"); }
        else if ch == '<' { out.append("&lt;"); }
        else if ch == '>' { out.append("&gt;"); }
        else if ch == '"' { out.append("&quot;"); }
        else { out.push(ch); }
    }
}

fn patch_slide_shape_text(book: opc::Book&, page: i64, elem_ordinal: i64, text: const u8[:]) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) || page < 0 || page >= sl.items.len { return false; }
    let key = ooxml::sheet_part(sl, page);
    let src = opc::read(book, key);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "sp", 4, shapes) || elem_ordinal < 0 || elem_ordinal >= shapes.len { return false; }
    let sp = shapes[elem_ordinal];
    let sub = src[sp.start..sp.end];
    var ts: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(sub, "t", 5, ts) || ts.len == 0 { return false; }
    let t0 = ts[0];
    var out: u8[>..] = [];
    out.append(src[..sp.start + t0.inner_start]);
    xml_escape_into(text, out);
    out.append(src[sp.start + t0.inner_end..]);
    return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
}

fn patch_slide_bg_color(book: opc::Book&, page: i64, hex: const u8[:]) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) || page < 0 || page >= sl.items.len || hex.len != 6 { return false; }
    let key = ooxml::sheet_part(sl, page);
    return patch_background_part(book,key,hex);
}

fn patch_background_part(book: opc::Book&, key: const u8[:], hex: const u8[:]) -> bool {
    if hex.len != 6 { return false; }
    for ch in hex { if hex_nibble(ch) < 0 { return false; } }
    let src = opc::read(book, key);
    var cslds: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "cSld", 2, cslds) || cslds.len == 0 { return false; }
    let cs = cslds[0];
    var bgs: xml_dom::Span[>..] = [];
    let _ = xml_dom::find_spans_at_depth(src[cs.start..cs.end], "bg", 2, bgs);
    var out: u8[>..] = [];
    if bgs.len > 1 || cslds.len != 1 || cs.inner_end == cs.end { return false; }
    if bgs.len > 0 {
        let bg = bgs[0];
        out.append(src[..cs.start + bg.start]);
        format(out, "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"", hex, "\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>");
        out.append(src[cs.start + bg.end..]);
    } else {
        out.append(src[..cs.inner_start]);
        format(out, "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"", hex, "\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>");
        out.append(src[cs.inner_start..]);
    }
    return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
}

fn patch_slide_shape_style(book: opc::Book&, page: i64, elem_ordinal: i64, mode: i64, hex: const u8[:]) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) || page < 0 || page >= sl.items.len { return false; }
    let key = ooxml::sheet_part(sl, page);
    let src = opc::read(book, key);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "sp", 4, shapes) || elem_ordinal < 0 || elem_ordinal >= shapes.len { return false; }
    let sp = shapes[elem_ordinal];
    let sub = src[sp.start..sp.end];
    var out: u8[>..] = [];
    if mode == 2 && hex.len == 6 {
        // Shape fill inside <p:spPr>
        var spprs: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(sub, "spPr", 2, spprs) || spprs.len == 0 { return false; }
        let pr = spprs[0];
        out.append(src[..sp.start + pr.inner_end]);
        format(out, "<a:solidFill><a:srgbClr val=\"", hex, "\"/></a:solidFill>");
        out.append(src[sp.start + pr.inner_end..]);
        return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
    }
    // Bold (mode==0) or Text Color (mode==1) inside first <a:r>
    var rs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(sub, "r", 4, rs) || rs.len == 0 { return false; }
    let r0 = rs[0];
    let r_start = sp.start + r0.start;
    let r_end = sp.start + r0.end;
    let r_inner = sp.start + r0.inner_start;
    var rprs: xml_dom::Span[>..] = [];
    let _ = xml_dom::find_spans_at_depth(src[r_start..r_end], "rPr", 2, rprs);
    if mode == 0 {
        if rprs.len > 0 {
            let rp = rprs[0];
            out.append(src[..r_start + rp.start]);
            out.append("<a:rPr lang=\"en-US\" b=\"1\" dirty=\"0\"/>");
            out.append(src[r_start + rp.end..]);
        } else {
            out.append(src[..r_inner]);
            out.append("<a:rPr lang=\"en-US\" b=\"1\" dirty=\"0\"/>");
            out.append(src[r_inner..]);
        }
    } else if hex.len == 6 {
        if rprs.len > 0 {
            let rp = rprs[0];
            out.append(src[..r_start + rp.start]);
            format(out, "<a:rPr lang=\"en-US\" dirty=\"0\"><a:solidFill><a:srgbClr val=\"", hex, "\"/></a:solidFill></a:rPr>");
            out.append(src[r_start + rp.end..]);
        } else {
            out.append(src[..r_inner]);
            format(out, "<a:rPr lang=\"en-US\" dirty=\"0\"><a:solidFill><a:srgbClr val=\"", hex, "\"/></a:solidFill></a:rPr>");
            out.append(src[r_inner..]);
        }
    } else { return false; }
    return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
}

fn delete_slide_shape(book: opc::Book&, page: i64, elem_ordinal: i64) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) || page < 0 || page >= sl.items.len { return false; }
    let key = ooxml::sheet_part(sl, page);
    let src = opc::read(book, key);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "sp", 4, shapes) || elem_ordinal < 0 || elem_ordinal >= shapes.len { return false; }
    let sp = shapes[elem_ordinal];
    var out: u8[>..] = [];
    out.append(src[..sp.start]);
    out.append(src[sp.end..]);
    return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
}

fn pptx_stage_px(book: const opc::Book&) -> i64, i64 {
    let pres = opc::read(book, "ppt/presentation.xml");
    var sw: i64 = 960;
    var sh: i64 = 720;
    let sz_at = find(pres, "sldSz");
    if sz_at >= 0 {
        let seg = pres[sz_at..min(pres.len, sz_at + 128)];
        let cx_at = find(seg, "cx=\"");
        if cx_at >= 0 {
            var p = cx_at + 4;
            var v: i64 = 0;
            while p < seg.len && seg[p] >= '0' && seg[p] <= '9' { if v < 100000000 { v = v * 10 + (seg[p] - '0'); } p++; }
            if v >= 1000000 { sw = clamp(v / 9525, 480, 1920); }
        }
        let cy_at = find(seg, "cy=\"");
        if cy_at >= 0 {
            var p = cy_at + 4;
            var v: i64 = 0;
            while p < seg.len && seg[p] >= '0' && seg[p] <= '9' { if v < 100000000 { v = v * 10 + (seg[p] - '0'); } p++; }
            if v >= 1000000 { sh = clamp(v / 9525, 360, 1440); }
        }
    }
    return sw, sh;
}

fn add_slide_box_cascaded(book: opc::Book&, page: i64, geom_kind: i64, text: const u8[:]) -> bool {
    if !slide_save::apply(book, false, page, text) { return false; }
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) || page < 0 || page >= sl.items.len { return true; }
    let key = ooxml::sheet_part(sl, page);
    let src = opc::read(book, key);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "sp", 4, shapes) || shapes.len == 0 { return true; }
    let ord = shapes.len - 1;
    let sw, sh = pptx_stage_px(book);
    let added = max(0, ord - 2);
    let ny = koffice_surface::slide_new_box_y(clamp(added, 0, 256), clamp(sh, 200, 4096));
    let col_w = max(200, (sw - 144) / 3);
    let nx = 72 + (added % 3) * col_w;
    let bw = max(180, col_w - 24);
    let geom_s = str(nx, ",", ny, ",", bw, ",68");
    if !patch_slide_shape_geom(book, page, ord, geom_s[..]) { return false; }
    if geom_kind == 0 { return true; }
    let src2 = opc::read(book,key);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src2,"sp",4,spans) || ord >= spans.len { return false; }
    let sp = spans[ord];
    let sub = src2[sp.start..sp.end];
    let preset: const u8[:] = if geom_kind == 1 { "roundRect" } else if geom_kind == 2 { "ellipse" }
        else if geom_kind == 3 { "rightArrow" } else { "rect" };
    let flag = " txBox=\"1\"";
    let old = "prst=\"rect\"";
    let box = find(sub,flag);
    let at = find(sub,old);
    if box < 0 || at < box+flag.len { return false; }
    let out = str(src2[..sp.start+box],sub[box+flag.len..at],"prst=\"",preset,"\"",src2[sp.start+at+old.len..]);
    return xml_dom::validate(out[..]) && opc::set_part(book,key,out[..]);
}

fn slide_selected_ordinal(deck: const pptx::PresentationDeck&, sel: i64) -> i64 {
    if sel < 0 || sel >= deck.elements.len { return -1; }
    if deck.elements[sel].slide_index != deck.active_slide ||
       deck.elements[sel].kind == pptx::ELEM_IMAGE || deck.elements[sel].kind == pptx::ELEM_TABLE || deck.elements[sel].kind == pptx::ELEM_CHART { return -1; }
    var ord = 0;
    for k in sel {
        if deck.elements[k].slide_index == deck.active_slide &&
           deck.elements[k].kind != pptx::ELEM_IMAGE && deck.elements[k].kind != pptx::ELEM_TABLE && deck.elements[k].kind != pptx::ELEM_CHART { ord++; }
    }
    return ord;
}

fn write_slides(ws: const DesktopWorkspace&, t: TabEntry, book: opc::Book&) -> bool {
    if t.cursor < 0 { return true; }
    var i = t.first;
    while i >= 0 {
        let ed = ws.edits[i];
        let text = ws.payloads[ed.off..ed.off+ed.size];
        if slide_order_edit(ed.kind) {
            if !write_slide_order(ws,book,ed) { return false; }
        } else if ed.kind == room::NOTES {
            if !slide_notes::set(book,ed.row,text) { return false; }
        } else if ed.kind == EDIT_SLIDE_ADD_BOX {
            if !add_slide_box_cascaded(book, ed.row, ed.delta, text) { return false; }
        } else if ed.kind == EDIT_SLIDE_GEOM {
            if !patch_slide_shape_geom(book, ed.row, ed.col, text) { return false; }
        } else if ed.kind == EDIT_SLIDE_ELEM_TEXT {
            if !patch_slide_shape_text(book, ed.row, ed.col, text) { return false; }
        } else if ed.kind == EDIT_SLIDE_DESIGN {
            if !apply_design(book,ed,text) { return false; }
        } else if ed.kind == EDIT_SLIDE_BG {
            if !patch_slide_bg_color(book, ed.row, text) { return false; }
        } else if ed.kind == EDIT_SLIDE_STYLE {
            if !patch_slide_shape_style(book, ed.row, ed.col, ed.delta, text) { return false; }
        } else if ed.kind == EDIT_SLIDE_DEL {
            if !delete_slide_shape(book, ed.row, ed.col) { return false; }
        } else if !slide_save::apply(book,ed.kind == EDIT_SLIDE,ed.row,text) { return false; }
        if i == t.cursor { return true; }
        i = ed.next;
    }
    return false;
}

fn notes_input(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    text: const u8[:], erase: bool) -> bool {
    let idx = deck.active_slide;
    if idx < 0 || idx >= deck.slides.len { return false; }
    let slide = deck.slides[idx];
    var next: u8[>..] = [];
    if erase {
        if slide.notes.len == 0 { return true; }
        var stops: i64[>..] = [];
        grapheme::offsets(slide.notes[..],stops);
        next.append(slide.notes[..stops[stops.len-2]]);
    } else {
        next.append(slide.notes[..]);
        next.append(text);
    }
    return commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: room::NOTES, row: idx, .. },next[..]);
}

// Copies are private to this workspace. A paste keeps a reference to its
// original bytes even when a later copy replaces the live clipboard.
fn slide_clipboard(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    action: const u8[:], explicit: bool = false) -> bool {
    let t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_PRESENTATION || ws.session.port != 0 || t.ime_composing ||
       t.overlay.active_dialog != ui_dialogs::DIALOG_NONE { return fail(ws,"slide_clipboard_unavailable"); }
    if deck.active_slide < 0 || deck.active_slide >= deck.slides.len { return fail(ws,"invalid_slide"); }
    if action == "paste_slide" {
        if ws.slide_copy.start == ws.slide_copy.end { return !explicit || fail(ws,"empty_slide_clipboard"); }
        let paste = Edit { slide_copy: ws.slide_copy, kind: EDIT_PASTE_SLIDE, .. };
        if !commit_local(ws,doc,sheet,calc,deck,md,pdoc,paste,"") { return false; }
        ws.retained_copies = ws.slide_copies.len;
        return true;
    }
    let cut = action == "cut_slide";
    if cut && deck.slides.len == 1 { return !explicit || fail(ws,"last_slide"); }
    var book = opc::Book { .. };
    var clip: u8[>..] = [];
    if !opc::open(tab_source(ws,t),book) || !write_slides(ws,t,book) ||
       !slide_arrange::capture_slide(book,deck.active_slide,clip) { return fail(ws,"unsupported_slide_clipboard"); }
    let same = ws.slide_copies[ws.slide_copy.start..ws.slide_copy.end] == clip[..];
    if !same && ws.retained_copies+clip.len > opc::MAX_INFLATED { return fail(ws,"slide_clipboard_limit"); }
    if cut && !commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_DELETE_SLIDE, .. },"") { return false; }
    if !same {
        ws.slide_copies.resize(ws.retained_copies,0);
        ws.slide_copies.append(clip[..]);
        ws.slide_copy = SlideCopy { start: ws.retained_copies, end: ws.slide_copies.len };
    }
    return true;
}

fn show_slide_view(t: TabEntry&, deck: pptx::PresentationDeck&, width: i64, height: i64, mode: i64) {
    deck.play_started = -1;
    deck.play_progress = 100;
    t.slide_view = mode;
    t.notes_focused = false;
    reveal_slide(t,deck,width,height);
}

// The first result says whether this event belongs to the presentation.
// Events outside the page and thumbnails still reach the common desktop controls.
fn presentation_event(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool,bool {
    let height = editor_height(ws);
    let t = ws.tabs[ws.active_tab];
    let count = deck.slides.len;
    // Full-screen Slideshow playback mode (VIEW_SLIDESHOW).
    if t.slide_view == pptx::VIEW_SLIDESHOW || t.slide_view == pptx::VIEW_PRESENTER {
        if ev.kind == kgpui_input::EVT_KEY_DOWN {
            let k = ev.key[..];
            if k == "Escape" {
                show_slide_view(ws.tabs[ws.active_tab], deck, ws.width, height, pptx::VIEW_NORMAL);
                return true, true;
            }
            if k == "ArrowRight" || k == "ArrowDown" || k == "Space" || k == " " || k == "Enter" {
                if deck.active_slide + 1 < count {
                    select_slide(ws.tabs[ws.active_tab], deck, deck.active_slide + 1, ws.width, height);
                } else {
                    show_slide_view(ws.tabs[ws.active_tab], deck, ws.width, height, pptx::VIEW_NORMAL);
                }
                return true, true;
            }
            if k == "ArrowLeft" || k == "ArrowUp" || k == "Backspace" {
                if deck.active_slide > 0 {
                    select_slide(ws.tabs[ws.active_tab], deck, deck.active_slide - 1, ws.width, height);
                }
                return true, true;
            }
            return true, true;
        }
        if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
            if ev.y >= height - 48 && ev.x >= 140 && ev.x < 240 {
                show_slide_view(ws.tabs[ws.active_tab], deck, ws.width, height, pptx::VIEW_NORMAL);
                return true, true;
            }
            if ev.y >= height - 48 && ev.x >= 18 && ev.x < 68 {
                if deck.active_slide > 0 {
                    select_slide(ws.tabs[ws.active_tab], deck, deck.active_slide - 1, ws.width, height);
                }
                return true, true;
            }
            if deck.active_slide + 1 < count {
                select_slide(ws.tabs[ws.active_tab], deck, deck.active_slide + 1, ws.width, height);
            } else {
                show_slide_view(ws.tabs[ws.active_tab], deck, ws.width, height, pptx::VIEW_NORMAL);
            }
            return true, true;
        }
        return true, false;
    }
    let sorter = t.slide_view == pptx::VIEW_SORTER;
    let lo = koffice_surface::office_layout(ws.width,height,t.ribbon.collapsed,t.surface);
    let rail = koffice_surface::slide_rail(ws.width,height,t.ribbon.collapsed,count,t.first_slide);
    let grid = koffice_surface::slide_sorter(ws.width,height,t.ribbon.collapsed,t.zoom_pct,count,t.first_slide);
    if ev.kind == kgpui_input::EVT_WHEEL && ev.mods == 0 && ev.x >= 0 && ev.x < (if sorter { ws.width } else { rail.width }) &&
       ev.y >= lo.workspace.y && ev.y < lo.status_bar.y && ev.delta_y != 0 {
        let amount = max(1,abs(ev.delta_y)/(if sorter { grid.row_stride } else { rail.stride }));
        let dir = if ev.delta_y < 0 { amount } else { -amount };
        ws.tabs[ws.active_tab].first_slide = if sorter {
            koffice_surface::slide_sorter(ws.width,height,t.ribbon.collapsed,t.zoom_pct,count,grid.start+dir*grid.cols).start
        } else { koffice_surface::slide_rail(ws.width,height,t.ribbon.collapsed,count,rail.start+dir).start };
        ws.tabs[ws.active_tab].slide_drop = -1;
        return true,true;
    }
    if ev.kind == kgpui_input::EVT_MOUSE_MOVE || ev.kind == kgpui_input::EVT_MOUSE_UP {
        if t.drag_handle >= 0 && t.selected_element >= 0 && t.selected_element < deck.elements.len {
            if ev.kind == kgpui_input::EVT_MOUSE_UP {
                let sel_idx = t.selected_element;
                let el = deck.elements[sel_idx];
                ws.tabs[ws.active_tab].drag_handle = -1;
                // Commit moved/resized geometry to ws.edits so Cmd+S persists to ppt/slides/slideN.xml.
                var ord = 0;
                for k in sel_idx {
                    if deck.elements[k].slide_index == deck.active_slide && deck.elements[k].kind != pptx::ELEM_IMAGE && deck.elements[k].kind != pptx::ELEM_TABLE && deck.elements[k].kind != pptx::ELEM_CHART {
                        ord++;
                    }
                }
                if ws.session.port == 0 && (el.x != t.drag_el_x || el.y != t.drag_el_y || el.w != t.drag_el_w || el.h != t.drag_el_h) {
                    var csv: u8[>..] = [];
                    format(csv, (el.x + 0.5) as i64, ",", (el.y + 0.5) as i64, ",", (el.w + 0.5) as i64, ",", (el.h + 0.5) as i64);
                    let _ = commit_local(ws, doc, sheet, calc, deck, md, pdoc,
                        Edit { kind: EDIT_SLIDE_GEOM, row: deck.active_slide, col: ord, .. }, csv[..]);
                }
                return true, true;
            }
            let spec = koffice_surface::PresentationSurfaceSpec {
                width: ws.width, height: height, ribbon_collapsed: t.ribbon.collapsed,
                notes_focused: t.notes_focused, rail_mode: t.slide_rail_mode,
                selected_element: t.selected_element, zoom_pct: t.zoom_pct, ..
            };
            let _, _, sw, sh = koffice_surface::slide_stage_rect(spec, deck);
            if sw > 0 && sh > 0 {
                let dx_u = ((ev.x - t.drag_start_x) * deck.stage_w) / sw;
                let dy_u = ((ev.y - t.drag_start_y) * deck.stage_h) / sh;
                var nx = t.drag_el_x;
                var ny = t.drag_el_y;
                var nw = t.drag_el_w;
                var nh = t.drag_el_h;
                let h = t.drag_handle;
                if h == 8 {
                    nx = clamp(nx + dx_u, 0.0, max(0.0, deck.stage_w - nw));
                    ny = clamp(ny + dy_u, 0.0, max(0.0, deck.stage_h - nh));
                    // Snap to horizontal stage center within 8 units.
                    let cx = nx + nw * 0.5;
                    if abs(cx - deck.stage_w * 0.5) <= 8.0 { nx = deck.stage_w * 0.5 - nw * 0.5; }
                } else {
                    if h == 2 || h == 3 || h == 4 { nw = max(24.0, nw + dx_u); }
                    if h == 4 || h == 5 || h == 6 { nh = max(20.0, nh + dy_u); }
                    if h == 0 || h == 6 || h == 7 {
                        let d = min(dx_u, nw - 24.0);
                        nx = max(0.0, nx + d);
                        nw = max(24.0, nw - d);
                    }
                    if h == 0 || h == 1 || h == 2 {
                        let d = min(dy_u, nh - 20.0);
                        ny = max(0.0, ny + d);
                        nh = max(20.0, nh - d);
                    }
                }
                deck.elements[t.selected_element].x = nx;
                deck.elements[t.selected_element].y = ny;
                deck.elements[t.selected_element].w = nw;
                deck.elements[t.selected_element].h = nh;
                deck.dirty = true;
                ws.tabs[ws.active_tab].dirty = true;
            }
            return true, true;
        }
        if t.slide_press < 0 { return true,ev.kind == kgpui_input::EVT_MOUSE_UP; }
        let slot = if sorter { koffice_surface::sorter_hit(grid,ev.x,ev.y,true) }
                   else { koffice_surface::slide_drop_slot(rail,ev.x,ev.y) };
        if ev.kind == kgpui_input::EVT_MOUSE_MOVE {
            ws.tabs[ws.active_tab].slide_drop = slot;
            return true,true;
        }
        ws.tabs[ws.active_tab].slide_drop = -1;
        ws.tabs[ws.active_tab].slide_press = -1;
        if t.slide_drop < 0 || slot < 0 || deck.active_slide != t.slide_press { return true,true; }
        let index = if slot > t.slide_press { slot-1 } else { slot };
        return true,commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_MOVE_SLIDE, col:index, .. },"");
    }
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        ws.tabs[ws.active_tab].slide_drop = -1;
        ws.tabs[ws.active_tab].slide_press = -1;
        ws.tabs[ws.active_tab].notes_focused = false;
        if ev.y >= lo.status_bar.y && ev.y < height {
            let dx = ev.x-koffice_surface::slide_mode_center(ws.width);
            if dx >= -12 && dx < 39 {
                let mode = if dx < 14 { pptx::VIEW_NORMAL } else { pptx::VIEW_SORTER };
                show_slide_view(ws.tabs[ws.active_tab],deck,ws.width,height,mode);
                return true,true;
            }
        }
        if ev.y < lo.workspace.y || ev.y >= lo.status_bar.y || ev.x < 0 || ev.x >= ws.width { return false,false; }
        if !sorter && rail.width == 0 && ev.x >= 8 && ev.x < 82 && ev.y >= lo.workspace.y+8 && ev.y < lo.workspace.y+40 {
            show_slide_view(ws.tabs[ws.active_tab],deck,ws.width,height,pptx::VIEW_SORTER);
            return true,true;
        }
        if sorter || ev.x < rail.width {
            if !sorter {
                let toggle = koffice_surface::slide_rail_toggle_hit(rail.width, lo.status_bar.y, lo.workspace.y, ev.x, ev.y);
                if toggle >= 0 {
                    ws.tabs[ws.active_tab].slide_rail_mode = toggle;
                    return true, true;
                }
                if t.slide_rail_mode == koffice_surface::PRES_RAIL_OUTLINE {
                    // Pick slide from outline list vertically.
                    let rail_bottom = if lo.status_bar.y - lo.workspace.y >= 140 { lo.status_bar.y - 30 } else { lo.status_bar.y };
                    var oy = lo.workspace.y + 12;
                    for si in rail.start..count {
                        if oy + 26 > rail_bottom { break; }
                        let start_y = oy;
                        var shown_title = false;
                        for el in deck.elements {
                            if el.slide_index != si { continue; }
                            if !shown_title && el.text.len > 0 { shown_title = true; oy += 24; }
                            else if oy + 18 <= rail_bottom { oy += 18; }
                        }
                        if !shown_title { oy += 24; }
                        oy += 4;
                        if ev.y >= start_y - 3 && ev.y < oy {
                            select_slide(ws.tabs[ws.active_tab], deck, si, ws.width, height);
                            return true, true;
                        }
                    }
                    return true, true;
                }
            }
            let slot = if sorter { koffice_surface::sorter_hit(grid,ev.x,ev.y) }
                       else { koffice_surface::slide_rail_hit(rail,ev.x,ev.y) };
            if slot == koffice_surface::SLIDE_ADD {
                return true,commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_SLIDE, .. },"");
            }
            if slot >= 0 {
                select_slide(ws.tabs[ws.active_tab],deck,slot,ws.width,height);
                if ws.session.port == 0 { ws.tabs[ws.active_tab].slide_press = slot; }
            }
            return true,true;
        }
        let spec = koffice_surface::PresentationSurfaceSpec { width: ws.width, height: height,
            ribbon_collapsed: t.ribbon.collapsed, notes_focused: t.notes_focused,
            rail_mode: t.slide_rail_mode, selected_element: t.selected_element, zoom_pct: t.zoom_pct, .. };
        if count > 0 && koffice_surface::notes_hit(spec,deck,ev.x,ev.y) {
            ws.tabs[ws.active_tab].notes_focused = true;
            ws.tabs[ws.active_tab].selected_element = -1;
            return true,true;
        }
        if count > 0 && !sorter {
            var h = koffice_surface::slide_handle_hit(spec, deck, t.selected_element, ev.x, ev.y);
            var hit_el = if h >= 0 { t.selected_element } else { koffice_surface::slide_stage_element_hit(spec, deck, ev.x, ev.y) };
            if hit_el >= 0 {
                if h < 0 { h = 8; }
                let el = deck.elements[hit_el];
                ws.tabs[ws.active_tab].selected_element = hit_el;
                ws.tabs[ws.active_tab].drag_handle = h;
                ws.tabs[ws.active_tab].drag_start_x = ev.x;
                ws.tabs[ws.active_tab].drag_start_y = ev.y;
                ws.tabs[ws.active_tab].drag_el_x = el.x;
                ws.tabs[ws.active_tab].drag_el_y = el.y;
                ws.tabs[ws.active_tab].drag_el_w = el.w;
                ws.tabs[ws.active_tab].drag_el_h = el.h;
                return true, true;
            } else {
                ws.tabs[ws.active_tab].selected_element = -1;
                ws.tabs[ws.active_tab].drag_handle = -1;
            }
        }
    }
    if ev.kind == kgpui_input::EVT_KEY_DOWN && t.notes_focused {
        if ev.key[..] == "Escape" { ws.tabs[ws.active_tab].notes_focused = false; return true,true; }
        if ev.key[..] == "Backspace" { return true,notes_input(ws,doc,sheet,calc,deck,md,pdoc,"",true); }
        if ev.key[..] == "Enter" { return true,notes_input(ws,doc,sheet,calc,deck,md,pdoc,"\n",false); }
    }
    // Inline text editing on a selected PPTX stage element (Enter/Text/IME -> EDIT_SLIDE_ELEM_TEXT).
    if !t.notes_focused && t.selected_element >= 0 && t.selected_element < deck.elements.len &&
       deck.elements[t.selected_element].slide_index == deck.active_slide &&
       deck.elements[t.selected_element].kind != pptx::ELEM_IMAGE && deck.elements[t.selected_element].kind != pptx::ELEM_TABLE && deck.elements[t.selected_element].kind != pptx::ELEM_CHART {
        if ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT {
            var ord = 0;
            for k in t.selected_element {
                if deck.elements[k].slide_index == deck.active_slide && deck.elements[k].kind != pptx::ELEM_IMAGE && deck.elements[k].kind != pptx::ELEM_TABLE && deck.elements[k].kind != pptx::ELEM_CHART {
                    ord++;
                }
            }
            var next: u8[>..] = [];
            next.append(deck.elements[t.selected_element].text[..]);
            next.append(ev.text[..]);
            let ok = commit_local(ws, doc, sheet, calc, deck, md, pdoc,
                Edit { kind: EDIT_SLIDE_ELEM_TEXT, row: deck.active_slide, col: ord, .. }, next[..]);
            return true, ok;
        }
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.key[..] == "Escape" {
            ws.tabs[ws.active_tab].selected_element = -1;
            return true, true;
        }
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.key[..] == "Delete" {
            var ord = 0;
            for k in t.selected_element {
                if deck.elements[k].slide_index == deck.active_slide && deck.elements[k].kind != pptx::ELEM_IMAGE && deck.elements[k].kind != pptx::ELEM_TABLE && deck.elements[k].kind != pptx::ELEM_CHART { ord++; }
            }
            ws.tabs[ws.active_tab].selected_element = -1;
            let ok = commit_local(ws, doc, sheet, calc, deck, md, pdoc,
                Edit { kind: EDIT_SLIDE_DEL, row: deck.active_slide, col: ord, .. }, "");
            return true, ok;
        }
        if ev.kind == kgpui_input::EVT_KEY_DOWN && (ev.key[..] == "ArrowLeft" || ev.key[..] == "ArrowRight" || ev.key[..] == "ArrowUp" || ev.key[..] == "ArrowDown") {
            let step: f64 = if (ev.mods & kgpui_input::MOD_SHIFT) != 0 { 16.0 } else { 4.0 };
            let el = deck.elements[t.selected_element];
            var nx = el.x;
            var ny = el.y;
            if ev.key[..] == "ArrowLeft" { nx = max(0.0, nx - step); }
            else if ev.key[..] == "ArrowRight" { nx = min(max(0.0, deck.stage_w - el.w), nx + step); }
            else if ev.key[..] == "ArrowUp" { ny = max(0.0, ny - step); }
            else { ny = min(max(0.0, deck.stage_h - el.h), ny + step); }
            var ord = 0;
            for k in t.selected_element {
                if deck.elements[k].slide_index == deck.active_slide && deck.elements[k].kind != pptx::ELEM_IMAGE && deck.elements[k].kind != pptx::ELEM_TABLE && deck.elements[k].kind != pptx::ELEM_CHART { ord++; }
            }
            let geom = str(nx as i64, ",", ny as i64, ",", max(12, el.w as i64), ",", max(12, el.h as i64));
            let ok = commit_local(ws, doc, sheet, calc, deck, md, pdoc,
                Edit { kind: EDIT_SLIDE_GEOM, row: deck.active_slide, col: ord, .. }, geom[..]);
            return true, ok;
        }
    }
    return false,false;
}

// Resolve shared parts from the selected slide, never from filename suffixes.
fn apply_design(book: opc::Book&, ed: Edit, value: const u8[:]) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,sl) || ed.row < 0 || ed.row >= sl.items.len { return false; }
    let part = ooxml::sheet_part(sl,ed.row);
    if ed.col == 2 { return slide_import::write_transition(book,part,value,ed.delta); }
    let layout = slide_import::related(book,part,"/slideLayout");
    let master = slide_import::related(book,layout[..],"/slideMaster");
    if !starts_with(master[..],"ppt/slideMasters/") || value.len != 6 { return false; }
    for ch in value { if hex_nibble(ch) < 0 { return false; } }
    if ed.col == 0 {
        if find(opc::read(book,master[..]),"<p:sldMaster") < 0 { return false; }
        return patch_background_part(book,master[..],value);
    }
    let theme = slide_import::related(book,master[..],"/theme");
    return starts_with(theme[..],"ppt/theme/") && slide_import::write_accent(book,theme[..],value);
}

// Advance from the native event loop, independently of keyboard autorepeat.
fn playback_tick(ws: DesktopWorkspace&, deck: pptx::PresentationDeck&, now: i64) -> bool {
    if ws.active_tab < 0 || ws.active_tab >= ws.tabs.len ||
        ws.tabs[ws.active_tab].surface != kgpui_theme::SURFACE_PRESENTATION ||
        (deck.view_mode != pptx::VIEW_SLIDESHOW && deck.view_mode != pptx::VIEW_PRESENTER) ||
        deck.active_slide < 0 || deck.active_slide >= deck.slides.len { return false; }
    let slide = deck.slides[deck.active_slide];
    if deck.play_started < 0 || now < deck.play_started { deck.play_started = now; }
    let elapsed = now - deck.play_started;
    if slide.advance_ms > 0 && elapsed >= slide.advance_ms {
        if deck.active_slide+1 < deck.slides.len {
            select_slide(ws.tabs[ws.active_tab],deck,deck.active_slide+1,ws.width,editor_height(ws));
            deck.play_started = now;
            deck.play_progress = if !ws.reduce_motion && deck.slides[deck.active_slide].transition != pptx::TRANS_NONE { 0 } else { 100 };
        } else {
            show_slide_view(ws.tabs[ws.active_tab],deck,ws.width,editor_height(ws),pptx::VIEW_NORMAL);
        }
        return true;
    }
    let duration = max(1,slide.transition_ms);
    let progress = if ws.reduce_motion || slide.transition == pptx::TRANS_NONE || elapsed >= duration { 100 }
        else { (elapsed * 100) / duration };
    if progress == deck.play_progress { return false; }
    deck.play_progress = progress;
    return true;
}
