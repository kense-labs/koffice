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
    let sorter = t.slide_view == pptx::VIEW_SORTER;
    let count = deck.slides.len;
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
            ribbon_collapsed: t.ribbon.collapsed, zoom_pct: t.zoom_pct, .. };
        if count > 0 && koffice_surface::notes_hit(spec,deck,ev.x,ev.y) {
            ws.tabs[ws.active_tab].notes_focused = true;
            return true,true;
        }
    }
    if ev.kind == kgpui_input::EVT_KEY_DOWN && t.notes_focused {
        if ev.key[..] == "Escape" { ws.tabs[ws.active_tab].notes_focused = false; return true,true; }
        if ev.key[..] == "Backspace" { return true,notes_input(ws,doc,sheet,calc,deck,md,pdoc,"",true); }
        if ev.key[..] == "Enter" { return true,notes_input(ws,doc,sheet,calc,deck,md,pdoc,"\n",false); }
    }
    return false,false;
}
