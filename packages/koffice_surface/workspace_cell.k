// Cell input is provisional until accepted. A native event is a text fragment,
// while set_cell, type_text and collaboration events are complete operations.
namespace koffice_workspace;
import std;
import kgpui;
import koffice_docx;
import koffice_xml;
import koffice_formula;
import koffice_grapheme;
import koffice_markdown;
import koffice_pdf;
import koffice_pptx;
import koffice_xlsx;
import koffice_collab;
import koffice_policy;
import .spreadsheet_surface;

fn begin_cell(ws: DesktopWorkspace&, calc: const formula::Workbook&) -> bool {
    var t = ws.tabs[ws.active_tab];
    var raw: u8[>..] = [];
    let idx = formula::find_cell(calc,t.active_sheet,t.active_row,t.active_col);
    if idx >= 0 {
        let c = calc.cells[idx];
        if c.has_formula {
            raw.push('=');
            raw.append(calc.formulas[c.formula_off..c.formula_off+c.formula_len]);
        } else { formula::format_val(c.cached,raw); }
    }
    if raw.len > 256 { return fail(ws,"cell_input_too_long"); }
    t.cell_input = koffice_surface::CellInput { active:true, prior_dirty:t.dirty, caret:raw.len, .. };
    t.cell_input.text.append(raw[..]);
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn preview_cell(sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&, t: TabEntry) -> bool {
    let raw = t.cell_input.text[..];
    let n,numeric = formula::parse_f64_strict(raw);
    let value = if numeric { formula::val_num(n) } else { formula::val_text(raw) };
    if !formula::set_cell_value(calc,t.active_sheet,t.active_row,t.active_col,value) { return false; }
    sheet.dirty = true;
    return true;
}

fn type_cell(ws: DesktopWorkspace&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    ev: const kgpui_input::UiEvent&) -> bool {
    var t = ws.tabs[ws.active_tab];
    let key = ev.key[..];
    let input = ev.text[..];
    if !xml_dom::valid_text(input) { return fail(ws,"invalid_text"); }
    if !t.cell_input.active {
        if input.len == 0 { return true; }
        t.cell_input = koffice_surface::CellInput { active:true,prior_dirty:t.dirty,.. };
    }
    let old = t.cell_input.text[..];
    var lo = t.cell_input.caret;
    var hi = lo;
    if ev.kind == kgpui_input::EVT_KEY_DOWN {
        var stops: i64[>..] = [];
        grapheme::offsets(old,stops);
        var left = 0;
        var right = old.len;
        for stop in stops {
            if stop < lo { left = stop; }
            if stop > lo { right = stop; break; }
        }
        if key == "ArrowLeft" || key == "ArrowRight" || key == "Home" || key == "End" {
            t.cell_input.caret = if key == "Home" { 0 } else if key == "End" { old.len }
                else if key == "ArrowLeft" { left } else { right };
            ws.tabs[ws.active_tab] = t;
            return true;
        }
        if key == "Backspace" { lo = left; }
        else if key == "Delete" { hi = right; }
        if lo == hi { return true; }
    }
    if old.len-(hi-lo)+input.len > 256 { return fail(ws,"cell_input_too_long"); }
    let next = str(old[..lo],input,old[hi..]);
    t.cell_input.text.clear();
    t.cell_input.text.append(next[..]);
    t.cell_input.caret = lo+input.len;
    t.cell_input.changed = true;
    t.dirty = true;
    // Preserve the immediate value preview without evaluating incomplete
    // formulas or appending one undo record per keystroke.
    if !preview_cell(sheet,calc,t) { return fail(ws,"invalid_edit"); }
    ws.tabs[ws.active_tab] = t;
    reveal_grid_selection(ws,sheet);
    ws.last_error.clear();
    return true;
}

fn finish_cell(ws: DesktopWorkspace&, doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cancel: bool = false) -> bool {
    if !policy::tab_index_valid(ws.active_tab,ws.tabs.len) { return true; }
    var t = ws.tabs[ws.active_tab];
    let draft = t.cell_input;
    if !draft.active { return true; }
    if cancel && draft.changed {
        t.dirty = draft.prior_dirty;
        if !project(ws,t,doc,sheet,calc,deck,md,pdoc) { return fail(ws,"restore_failed"); }
        ws.tabs[ws.active_tab] = t;
    } else if draft.changed {
        let raw = draft.text[..];
        if starts_with(raw,"=") {
            var syntax = formula::Syntax { .. };
            if !formula::check_syntax(raw[1..],syntax) { return fail(ws,"invalid_formula"); }
        }
        if raw.len == 0 {
            let clear = Edit { kind:room::FILL,row:t.active_row,col:t.active_col,delta:0,.. };
            if !commit_edit(ws,doc,sheet,calc,deck,md,pdoc,clear,"") { return false; }
        } else if !commit_text(ws,doc,sheet,calc,deck,md,pdoc,raw) { return false; }
    }
    ws.tabs[ws.active_tab].cell_input = koffice_surface::CellInput { .. };
    ws.last_error.clear();
    return true;
}

// A failed optimistic save must keep the draft editable and preserve any redo
// branch that existed before the attempted commit.
fn save_cell(ws: DesktopWorkspace&, doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    let t = ws.tabs[ws.active_tab];
    let next = if t.cursor >= 0 { ws.edits[t.cursor].next } else { -1 };
    let count = ws.edits.len;
    let size = ws.payloads.len;
    if !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return false; }
    if save_active_to_disk(ws,sheet,deck,pdoc) { return true; }
    ws.tabs[ws.active_tab] = t;
    if ws.edits.len > count {
        ws.edits.pop();
        ws.payloads.resize(size,0);
        if t.cursor >= 0 { ws.edits[t.cursor].next = next; }
        if !project(ws,t,doc,sheet,calc,deck,md,pdoc) || !preview_cell(sheet,calc,t) {
            return fail(ws,"restore_failed");
        }
    }
    return false;
}
