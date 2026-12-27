// Scripted page operations retain the actual page indexes in the workspace
// undo chain. One action has one history entry, regardless of selection size.
namespace koffice_workspace;
import std;
import json;
import kgpui;
import koffice_ui;
import koffice_pdf;
import dictionary;
import .pdf_output;

struct PdfSelection {
    start: i64 = 0,
    end: i64 = 0,
}

fn pdf_page_edit(kind: i64) -> bool {
    return kind == EDIT_PDF_REORDER || kind == EDIT_PDF_REMOVE || kind == EDIT_PDF_TURN;
}

fn apply_pdf_pages(pdoc: pdf::PdfDocument&, edit: Edit, indexes: const i64[:]) -> bool {
    if edit.kind == EDIT_PDF_REORDER { return pdf::set_page_order(pdoc,indexes); }
    if edit.kind == EDIT_PDF_REMOVE { return pdf::delete_pages(pdoc,indexes); }
    for index in indexes {
        if !pdf::rotate_page(pdoc,index,edit.delta) { return false; }
    }
    return true;
}

fn edit_pdf_pages(ws: DesktopWorkspace&, pdoc: pdf::PdfDocument&, action: const u8[:],
                  indexes: const i64[:], degrees: i64) -> bool {
    var tab = ws.tabs[ws.active_tab];
    let order = action == "reorder_pdf_pages";
    let deleting = action == "delete_pdf_pages";
    if order && indexes.len != pdoc.pages.len { return fail(ws,"invalid_page_order"); }
    if deleting && indexes.len >= pdoc.pages.len { return fail(ws,"last_pdf_page"); }
    if order {
        var same = true;
        for index,i in indexes { if index != i { same = false; break; } }
        if same { return true; }
    }
    if !pdoc.insert_allowed || ((order || deleting) && !pdf::can_change_page_order(pdoc)) {
        return fail(ws,"unsupported_pdf_page_edit");
    }
    let kind = if order { EDIT_PDF_REORDER } else if deleting { EDIT_PDF_REMOVE } else { EDIT_PDF_TURN };
    let selection = PdfSelection { start:ws.pdf_indexes.len, end:ws.pdf_indexes.len+indexes.len };
    var ed = Edit { pages:selection, kind:kind, row:pdoc.active_page, delta:degrees, .. };
    if !apply_pdf_pages(pdoc,ed,indexes) { return fail(ws,"invalid_pdf_page_edit"); }
    ed.col = pdoc.active_page;
    ws.pdf_indexes.append(indexes);
    pdf_after_page_edit(tab,ed.col);
    return record_edit(ws,tab,ed,"");
}

fn script_pdf_pages(ws: DesktopWorkspace&, pdoc: pdf::PdfDocument&, act: const u8[:], step: json::Node&,
                    reserved: const u8[:][:], explicit_files: dictionary<u8[32],bool>&) -> bool {
    var t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_PDF { return fail(ws,"invalid_pdf_source"); }
    if t.ime_composing || t.overlay.active_dialog != ui_dialogs::DIALOG_NONE || t.pdf_confirm {
        return fail(ws,"pdf_selection_unavailable");
    }
    if act == "select_pdf_page" {
        let index = j_int(json::member(step,"index"),-1);
        if index < 0 || index >= pdoc.pages.len { return fail(ws,"invalid_page_range"); }
        pdf_go_to(t,pdoc,index);
        t.pdf_search.focused = false;
        ws.tabs[ws.active_tab] = t;
        return true;
    }
    if ws.session.port > 0 { return fail(ws,"protected_room_source"); }
    var indexes: i64[>..] = [];
    let pages = json::member(step,if act == "reorder_pdf_pages" { "pageOrder" } else { "pageIndexes" });
    if pages {
        if pdoc.pages.len > 4096 { return fail(ws,"invalid_page_range"); }
        json::each(pages) { item =>
            let index,_ = json::as_i64(item);
            if index >= pdoc.pages.len { return fail(ws,"invalid_page_range"); }
            indexes.push(index);
        }
        if act != "extract_pdf_pages" {
            return edit_pdf_pages(ws,pdoc,act,indexes[..],j_int(json::member(step,"degrees"),0));
        }
    }
    let source = str(tab_path(ws,t));
    let reason,bytes = pdf_output::write_pages(pdoc,source[..],act == "split_pdf_after_page",
        reserved,explicit_files,ws.last_pdf_exports,indexes[..]);
    if reason.len > 0 { return fail(ws,reason); }
    ws.last_pdf_export_bytes = bytes;
    return true;
}
