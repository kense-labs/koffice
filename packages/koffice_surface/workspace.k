// KOffice Multi-Tab Desktop Workspace Engine with Real Disk File I/O,
// Interactive Scripted Action Execution, IME Guard, Undo/Redo, Overlays, and Live Rendering.
namespace koffice_workspace;
import std;
import os;
import json;
import koffice_policy;
import koffice_opc;
import koffice_xml;
import koffice_raster;
import koffice_i18n;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import .document_surface;
import .spreadsheet_surface;
import .presentation_surface;
import .markdown_surface;
import .pdf_surface;
import .overlay_render;

struct TabEntry {
    open: bool = true,
    surface: i64 = kgpui_theme::SURFACE_DOCUMENT,
    path: u8[..256] = "",
    dirty: bool = false,
    content_gen: i64 = 0,
    saved_gen: i64 = 0,
    undo_depth: i64 = 0,
    redo_depth: i64 = 0,
    save_count: i64 = 0,
    zoom_pct: i64 = 100,
    ime_composing: bool = false,
    md_mode: i64 = markdown::MODE_SPLIT,
    md_split_pct: i64 = 50,
    ribbon: ui_chrome::RibbonState = ui_chrome::RibbonState { .. },
    overlay: ui_dialogs::OverlayState = ui_dialogs::OverlayState { .. },
    last_added_text: u8[..256] = "",
    last_undo_text: u8[..256] = "",
}

root struct DesktopWorkspace {
    tabs: TabEntry[>..] = [],
    active_tab: i64 = -1,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    locale: i64 = i18n::LOCALE_ZH_CN,
    width: i64 = 1280,
    height: i64 = 800,
    events_processed: i64 = 0,
    last_pdf_export_bytes: i64 = 0,
    md_source: u8[>..] = [],
    last_error: u8[..128] = "",
}

fn parse_num_f64(raw_in: const u8[:]) -> f64, bool {
    let s = trim(raw_in);
    if s.len == 0 { return 0.0, false; }
    var i = 0;
    var neg = false;
    if s[i] == '-' { neg = true; i++; }
    else if s[i] == '+' { i++; }
    if i >= s.len { return 0.0, false; }
    var val: f64 = 0.0;
    var digits = 0;
    while i < s.len && s[i] >= '0' && s[i] <= '9' {
        val = val * 10.0 + (s[i] - '0');
        digits++;
        i++;
    }
    if i < s.len && s[i] == '.' {
        i++;
        var div: f64 = 10.0;
        while i < s.len && s[i] >= '0' && s[i] <= '9' {
            val += (s[i] - '0') / div;
            div *= 10.0;
            digits++;
            i++;
        }
    }
    if digits == 0 || i != s.len { return 0.0, false; }
    return if neg { -val } else { val }, true;
}

fn detect_surface_from_path(path: const u8[:]) -> i64 {
    if ends_with(path, ".xlsx") || ends_with(path, ".XLSX") { return kgpui_theme::SURFACE_SPREADSHEET; }
    if ends_with(path, ".pptx") || ends_with(path, ".PPTX") { return kgpui_theme::SURFACE_PRESENTATION; }
    if ends_with(path, ".md") || ends_with(path, ".markdown") || ends_with(path, ".MD") { return kgpui_theme::SURFACE_MARKDOWN; }
    if ends_with(path, ".pdf") || ends_with(path, ".PDF") { return kgpui_theme::SURFACE_PDF; }
    return kgpui_theme::SURFACE_DOCUMENT;
}

// Extract all `<w:t>...</w:t>` paragraph text runs from a DOCX OPC archive into WriterDocument.
fn load_docx_into_writer(raw: const u8[:], doc: writer::WriterDocument&) -> bool {
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return false; }
    let dxml = opc::read(book, "word/document.xml");
    if dxml.len == 0 { return false; }
    writer::doc_init(doc, "KOffice Document", "KOffice");
    var pos = 0;
    var found_any = false;
    while pos < dxml.len {
        let p0 = find(dxml[pos..], "<w:p");
        if p0 < 0 { break; }
        let ps = pos + p0;
        let pe = find(dxml[ps..], "</w:p>");
        if pe < 0 { break; }
        let pchunk = dxml[ps..ps + pe];
        var ptext: u8[>..] = [];
        var tp = 0;
        while tp < pchunk.len {
            let t0 = find(pchunk[tp..], "<w:t");
            if t0 < 0 { break; }
            let ts = tp + t0;
            let gt = find(pchunk[ts..], ">");
            if gt < 0 { break; }
            let cs = ts + gt + 1;
            let te = find(pchunk[cs..], "</w:t>");
            if te < 0 { break; }
            ptext.append(pchunk[cs..cs + te]);
            tp = cs + te + 6;
        }
        if ptext.len > 0 {
            if !found_any { writer::add_heading(doc, 1, ptext[..]); }
            else { writer::add_paragraph(doc, ptext[..], 24); }
            found_any = true;
        }
        pos = ps + pe + 6;
    }
    if !found_any { writer::add_paragraph(doc, "Empty Document", 24); }
    return true;
}

// Load sheet1 cells from an XLSX OPC archive into SpreadsheetModel + formula::Workbook.
fn load_xlsx_into_model(raw: const u8[:], sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&) -> bool {
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return false; }
    let sxml = opc::read(book, "xl/worksheets/sheet1.xml");
    if sxml.len == 0 { return false; }
    xlsx::model_init(sheet, calc);
    var sst = xlsx_ops::SharedStringTable { .. };
    let _ = xlsx_ops::sst_parse(book, sst);
    var pos = 0;
    while pos < sxml.len {
        let c0 = find(sxml[pos..], "<c ");
        if c0 < 0 { break; }
        let cs = pos + c0;
        let ce = find(sxml[cs..], "</c>");
        let sc = find(sxml[cs..], "/>");
        if sc >= 0 && (ce < 0 || sc < ce) { pos = cs + sc + 2; continue; }
        if ce < 0 { break; }
        let chunk = sxml[cs..cs + ce];
        let rpos = find(chunk, "r=\"");
        if rpos >= 0 {
            let rs = rpos + 3;
            let re = find(chunk[rs..], "\"");
            if re > 0 {
                let row0, col0, ok_a1 = formula::parse_a1(chunk[rs..rs + re]);
                if ok_a1 && row0 >= 0 && col0 >= 0 && row0 < 500 && col0 < 50 {
                    let f0 = find(chunk, "<f>");
                    let f1 = find(chunk, "</f>");
                    let t0 = find(chunk, "<t>");
                    let t1 = find(chunk, "</t>");
                    let v0 = find(chunk, "<v>");
                    let v1 = find(chunk, "</v>");
                    let is_shared = find(chunk, "t=\"s\"") >= 0;
                    if f0 >= 0 && f1 > f0 + 3 {
                        var expr: u8[>..] = [];
                        xlsx_ops::unescape_xml_into(chunk[f0 + 3..f1], expr);
                        xlsx::user_set_formula(sheet, calc, 0, row0, col0, expr[..]);
                    } else if is_shared && v0 >= 0 && v1 > v0 + 3 {
                        let sidx_val, ok_si = parse_int(trim(chunk[v0 + 3..v1]));
                        if ok_si {
                            let txt, ok_t = xlsx_ops::sst_get(sst, sidx_val);
                            if ok_t { xlsx::user_set_text(sheet, calc, 0, row0, col0, txt); }
                        }
                    } else if t0 >= 0 && t1 > t0 + 3 {
                        var txt: u8[>..] = [];
                        xlsx_ops::unescape_xml_into(chunk[t0 + 3..t1], txt);
                        xlsx::user_set_text(sheet, calc, 0, row0, col0, txt[..]);
                    } else if v0 >= 0 && v1 > v0 + 3 {
                        let num, ok_n = parse_num_f64(chunk[v0 + 3..v1]);
                        if ok_n { xlsx::user_set_number(sheet, calc, 0, row0, col0, num); }
                        else { xlsx::user_set_text(sheet, calc, 0, row0, col0, chunk[v0 + 3..v1]); }
                    }
                }
            }
        }
        pos = cs + ce + 4;
    }
    xlsx::on_derived_recalculate(sheet, calc);
    sheet.dirty = false;
    return true;
}

// Load slides from a PPTX OPC archive into PresentationDeck.
fn load_pptx_into_deck(raw: const u8[:], deck: pptx::PresentationDeck&) -> bool {
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return false; }
    pptx::deck_init(deck);
    var snum = 1;
    while snum <= 32 {
        let spath = str("ppt/slides/slide", snum, ".xml");
        let sxml = opc::read(book, spath[..]);
        if sxml.len == 0 { break; }
        let sidx = pptx::add_slide(deck, if snum == 1 { pptx::LAYOUT_TITLE } else { pptx::LAYOUT_TITLE_CONTENT });
        var tp = 0;
        var y_off: f64 = 90.0;
        while tp < sxml.len {
            let t0 = find(sxml[tp..], "<a:t>");
            if t0 < 0 { break; }
            let ts = tp + t0 + 5;
            let te = find(sxml[ts..], "</a:t>");
            if te < 0 { break; }
            let txt = sxml[ts..ts + te];
            if txt.len > 0 {
                pptx::add_element(deck, sidx, pptx::ELEM_TEXT, 80.0, y_off, 780.0, 64.0, txt);
                y_off += 84.0;
            }
            tp = ts + te + 6;
        }
        snum++;
    }
    if deck.slides.len == 0 {
        pptx::add_slide(deck, pptx::LAYOUT_TITLE);
    }
    return true;
}

// Open a real file from disk into a new tab in DesktopWorkspace!
fn open_tab_from_disk(
    ws: DesktopWorkspace&,
    path: const u8[:],
    doc: writer::WriterDocument&,
    sheet: xlsx::SpreadsheetModel&,
    calc: formula::Workbook&,
    deck: pptx::PresentationDeck&,
    md: markdown::MdDocument&,
    pdoc: pdf::PdfDocument&
) -> i64 {
    var raw: u8[>..] = [];
    if !read_file(path, raw) {
        ws.last_error.clear(); ws.last_error.append("file_read_failed");
        return -1;
    }
    let surf = detect_surface_from_path(path);
    var ok_load = false;
    if surf == kgpui_theme::SURFACE_DOCUMENT {
        ok_load = load_docx_into_writer(raw[..], doc);
    } else if surf == kgpui_theme::SURFACE_SPREADSHEET {
        ok_load = load_xlsx_into_model(raw[..], sheet, calc);
    } else if surf == kgpui_theme::SURFACE_PRESENTATION {
        ok_load = load_pptx_into_deck(raw[..], deck);
    } else if surf == kgpui_theme::SURFACE_MARKDOWN {
        ws.md_source.clear();
        ws.md_source.append(raw[..]);
        markdown::parse(raw[..], md);
        ok_load = true;
    } else {
        ok_load = pdf::open_bytes(raw[..], pdoc);
    }
    if !ok_load {
        ws.last_error.clear(); ws.last_error.append("document_parse_failed");
        return -1;
    }

    var tab = TabEntry {
        open: true,
        surface: surf,
        dirty: false,
        content_gen: 0,
        saved_gen: 0,
        undo_depth: 0,
        redo_depth: 0,
        save_count: 0,
        zoom_pct: 100,
        ime_composing: false,
        md_mode: markdown::MODE_SPLIT,
        md_split_pct: 50,
        ribbon: ui_chrome::init_ribbon(surf, ws.width, false),
        overlay: ui_dialogs::OverlayState { .. },
        ..
    };
    tab.path.append(path[..min(path.len, 256)]);
    ws.tabs.push(tab);
    ws.active_tab = ws.tabs.len - 1;
    return ws.active_tab;
}

fn switch_tab(ws: DesktopWorkspace&, idx: i64) -> bool {
    if !policy::tab_index_valid(idx, ws.tabs.len) { return false; }
    if !ws.tabs[idx].open { return false; }
    ws.active_tab = idx;
    return true;
}

fn close_tab(ws: DesktopWorkspace&, idx: i64, confirm_discard: bool) -> bool {
    if !policy::tab_index_valid(idx, ws.tabs.len) { return false; }
    if !ws.tabs[idx].open { return false; }
    if !policy::tab_close_allowed(ws.tabs[idx].dirty, confirm_discard) {
        ws.last_error.clear(); ws.last_error.append("dirty_tab_close_blocked");
        return false;
    }
    var t = ws.tabs[idx];
    t.open = false;
    ws.tabs[idx] = t;
    if ws.active_tab == idx {
        ws.active_tab = -1;
        for i in ws.tabs.len {
            if ws.tabs[i].open { ws.active_tab = i; break; }
        }
    }
    return true;
}

fn record_edit_on_active(ws: DesktopWorkspace&, added_text: const u8[:]) {
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return; }
    var t = ws.tabs[ws.active_tab];
    t.content_gen++;
    t.dirty = true;
    if policy::undo_depth_bounded(t.undo_depth + 1, 500) { t.undo_depth++; }
    t.redo_depth = 0; // New edit always clears redo stack (UndoRedoHistory.tla)!
    t.last_added_text.clear();
    t.last_added_text.append(added_text[..min(added_text.len, 256)]);
    ws.tabs[ws.active_tab] = t;
}

// Save active tab back to disk atomically using real format writers!
fn save_active_to_disk(
    ws: DesktopWorkspace&,
    doc: const writer::WriterDocument&,
    sheet: const xlsx::SpreadsheetModel&,
    calc: const formula::Workbook&,
    deck: const pptx::PresentationDeck&,
    md: const markdown::MdDocument&,
    pdoc: const pdf::PdfDocument&
) -> bool {
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    let t = ws.tabs[ws.active_tab];
    if t.path.len == 0 { return false; }
    let snap_gen = t.content_gen;
    var ok_write = false;

    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        // Re-open original DOCX archive (preserving all parts/styles) and append new paragraphs!
        var orig: u8[>..] = [];
        var book = opc::Book { .. };
        if read_file(t.path[..], orig) && opc::open(orig[..], book) {
            if t.last_added_text.len > 0 {
                var new_p: u8[>..] = [];
                var new_n: u8[>..] = [];
                ooxml_edit::add_paragraph(book, t.last_added_text[..], new_p, new_n);
            }
            var out_zip: u8[>..] = [];
            if opc::save_book(book, out_zip) {
                ok_write = write_file_atomic(t.path[..], out_zip[..]);
            }
        }
    } else if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
        var orig: u8[>..] = [];
        var book = opc::Book { .. };
        if read_file(t.path[..], orig) && opc::open(orig[..], book) {
            var sl = ooxml::SheetList { .. };
            var sname: u8[..64] = "";
            if ooxml::list_sheets(book, sl) && sl.items.len > 0 {
                let sn = ooxml::sheet_name(sl, 0);
                sname.append(sn[..min(sn.len, 64)]);
            } else {
                sname.append("Sheet1");
            }
            let sheet_sel = str("/", sname[..]);
            // Sync modified cells from sheet model back into sheet1.xml and recalculate!
            var dummy_node: u8[>..] = [];
            for cell in calc.cells {
                var a1: u8[>..] = [];
                xlsx_ops::make_a1(cell.row, cell.col, a1);
                let cpath = str(sheet_sel[..], "/", a1[..]);
                if cell.has_formula {
                    let expr = calc.formulas[cell.formula_off..cell.formula_off + cell.formula_len];
                    xlsx_ops::set_cell_formula(book, sheet_sel[..], a1[..], expr);
                } else if cell.cached.kind == formula::VAL_NUMBER {
                    var nbuf: u8[>..] = [];
                    format(nbuf, cell.cached.num);
                    ooxml_edit::set_value(book, cpath[..], nbuf[..], true, dummy_node);
                } else if cell.cached.kind == formula::VAL_TEXT {
                    ooxml_edit::set_value(book, cpath[..], cell.cached.text[..], false, dummy_node);
                }
            }
            let _, _ = xlsx_ops::recalculate_book(book);
            var out_zip: u8[>..] = [];
            if opc::save_book(book, out_zip) {
                ok_write = write_file_atomic(t.path[..], out_zip[..]);
            }
        }
    } else if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        var out_zip: u8[>..] = [];
        if pptx::export_to_opc(deck, out_zip) {
            ok_write = write_file_atomic(t.path[..], out_zip[..]);
        }
    } else if t.surface == kgpui_theme::SURFACE_MARKDOWN {
        ok_write = write_file_atomic(t.path[..], ws.md_source[..]);
    } else {
        var out_pdf: u8[>..] = [];
        if pdf::export_organized_pdf(pdoc, out_pdf) {
            ok_write = write_file_atomic(t.path[..], out_pdf[..]);
        }
    }

    if !ok_write { return false; }
    var mut_t = ws.tabs[ws.active_tab];
    mut_t.save_count++;
    if policy::save_snapshot_fresh(snap_gen, mut_t.content_gen, true) {
        mut_t.saved_gen = snap_gen;
        mut_t.dirty = false;
    }
    ws.tabs[ws.active_tab] = mut_t;
    return true;
}

fn j_int(n: json::Node?, fb: i64) -> i64 {
    guard n else { return fb; }
    match n.val {
        Int v => { return v.v; },
        _ => { return fb; },
    }
}

// Execute a JSON array of interactive UI actions against the live DesktopWorkspace!
fn exec_script_json(
    ws: DesktopWorkspace&,
    script_json: const u8[:],
    doc: writer::WriterDocument&,
    sheet: xlsx::SpreadsheetModel&,
    calc: formula::Workbook&,
    deck: pptx::PresentationDeck&,
    md: markdown::MdDocument&,
    pdoc: pdf::PdfDocument&,
    cm: ui_context::ContextMenu&
) -> bool {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, jerr = json::parse(script_json, nodes, buf);
    if jerr.len > 0 { return false; }
    var ok_all = true;
    var md_dirty_parse = false;
    var cm_pending = false;
    var cm_surf: i64 = 0;
    var cm_rx: i64 = 240;
    var cm_ry: i64 = 220;
    if root {
    json::each(root) { step =>
        let act, ok_a = json::as_string(json::member(step, "action"));
        if ok_a {
            ws.events_processed++;
            let has_tab = policy::tab_index_valid(ws.active_tab, ws.tabs.len);
            if act == "ime_start" && has_tab {
                var t = ws.tabs[ws.active_tab];
                t.ime_composing = true;
                t.ribbon.ime_composing = true;
                ws.tabs[ws.active_tab] = t;
            } else if act == "ime_update" && has_tab {
                // Intermediate IME composition NEVER alters undo stack or document content
            } else if (act == "ime_commit" || act == "type_text") && has_tab {
                let txt, _ = json::as_string(json::member(step, "text"));
                var t = ws.tabs[ws.active_tab];
                t.ime_composing = false;
                t.ribbon.ime_composing = false;
                ws.tabs[ws.active_tab] = t;
                if txt.len > 0 {
                    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
                        writer::add_paragraph(doc, txt, 24);
                    } else if t.surface == kgpui_theme::SURFACE_PRESENTATION {
                        let sidx = if deck.slides.len > 0 { deck.slides.len - 1 } else { pptx::add_slide(deck, pptx::LAYOUT_TITLE) };
                        pptx::add_element(deck, sidx, pptx::ELEM_TEXT, 80.0, 260.0, 640.0, 60.0, txt);
                    } else if t.surface == kgpui_theme::SURFACE_MARKDOWN {
                        if ws.md_source.len > 0 && ws.md_source[ws.md_source.len - 1] != '\n' { ws.md_source.push('\n'); }
                        ws.md_source.append(txt);
                        ws.md_source.push('\n');
                        md_dirty_parse = true;
                    } else if t.surface == kgpui_theme::SURFACE_PDF {
                        pdf::add_annotation(pdoc, pdoc.active_page, pdf::TOOL_FREETEXT, 0.15, 0.25, 0.45, 0.08, 0xFFEA00, txt);
                    }
                    record_edit_on_active(ws, txt);
                }
            } else if act == "set_cell" && has_tab && ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_SPREADSHEET {
                let r = j_int(json::member(step, "row"), 0);
                let c = j_int(json::member(step, "col"), 0);
                let fexpr, ok_f = json::as_string(json::member(step, "formula"));
                let txt, ok_tx = json::as_string(json::member(step, "text"));
                let num_s, ok_ns = json::as_string(json::member(step, "number"));
                if ok_f && fexpr.len > 0 {
                    xlsx::user_set_formula(sheet, calc, 0, r, c, fexpr);
                    xlsx::on_derived_recalculate(sheet, calc);
                    record_edit_on_active(ws, fexpr);
                } else if ok_ns && num_s.len > 0 {
                    let nv, ok_n = parse_num_f64(num_s);
                    if ok_n {
                        xlsx::user_set_number(sheet, calc, 0, r, c, nv);
                        xlsx::on_derived_recalculate(sheet, calc);
                        record_edit_on_active(ws, num_s);
                    }
                } else if ok_tx {
                    xlsx::user_set_text(sheet, calc, 0, r, c, txt);
                    record_edit_on_active(ws, txt);
                }
            } else if act == "add_slide" && has_tab && ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_PRESENTATION {
                let title, _ = json::as_string(json::member(step, "text"));
                let sidx = pptx::add_slide(deck, pptx::LAYOUT_TITLE_CONTENT);
                if title.len > 0 { pptx::add_element(deck, sidx, pptx::ELEM_TEXT, 80.0, 90.0, 760.0, 64.0, title); }
                record_edit_on_active(ws, title);
            } else if act == "rotate_pdf" && has_tab && ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_PDF {
                let delta = j_int(json::member(step, "delta"), 90);
                if pdf::rotate_page(pdoc, pdoc.active_page, delta) {
                    record_edit_on_active(ws, "rotate");
                }
            } else if act == "shortcut" && has_tab {
                let key, _ = json::as_string(json::member(step, "key"));
                let mods = j_int(json::member(step, "mods"), ui_shortcuts::MOD_CMD);
                var t = ws.tabs[ws.active_tab];
                let cmd = ui_shortcuts::dispatch_shortcut(
                    t.surface, key, mods, t.ime_composing, t.overlay.active_dialog != ui_dialogs::DIALOG_NONE
                );
                if cmd == ui_shortcuts::CMD_UNDO && t.undo_depth > 0 {
                    t.undo_depth--;
                    t.redo_depth++;
                    t.content_gen++;
                    t.last_undo_text = t.last_added_text;
                    if t.surface == kgpui_theme::SURFACE_DOCUMENT && doc.blocks.len > 1 { doc.blocks.pop(); }
                    else if t.surface == kgpui_theme::SURFACE_PDF { pdf::undo_annotation(pdoc); }
                    ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_REDO && t.redo_depth > 0 {
                    t.redo_depth--;
                    t.undo_depth++;
                    t.content_gen++;
                    if t.surface == kgpui_theme::SURFACE_DOCUMENT && t.last_undo_text.len > 0 {
                        writer::add_paragraph(doc, t.last_undo_text[..], 24);
                    } else if t.surface == kgpui_theme::SURFACE_PDF { pdf::redo_annotation(pdoc); }
                    ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_SAVE {
                    if !save_active_to_disk(ws, doc, sheet, calc, deck, md, pdoc) { ok_all = false; }
                } else if cmd == ui_shortcuts::CMD_FIND || cmd == ui_shortcuts::CMD_REPLACE {
                    ui_dialogs::open_dialog(t.overlay, ui_dialogs::DIALOG_FIND_REPLACE);
                    t.ribbon.dialog_open = true;
                    ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_TOGGLE_RIBBON {
                    ui_chrome::toggle_collapsed_shortcut(t.ribbon);
                    ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_ESCAPE {
                    ui_dialogs::dismiss_top_layer(t.overlay, t.ime_composing);
                    cm.open = false;
                    t.ribbon.dialog_open = t.overlay.active_dialog != ui_dialogs::DIALOG_NONE;
                    ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_MD_VISUAL {
                    t.md_mode = markdown::MODE_VISUAL; ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_MD_SOURCE {
                    t.md_mode = markdown::MODE_SOURCE; ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_MD_SPLIT {
                    t.md_mode = markdown::MODE_SPLIT; ws.tabs[ws.active_tab] = t;
                } else if cmd == ui_shortcuts::CMD_ZOOM_IN {
                    if policy::zoom_pct_bounded(t.zoom_pct + 10) { t.zoom_pct += 10; ws.tabs[ws.active_tab] = t; }
                } else if cmd == ui_shortcuts::CMD_ZOOM_OUT {
                    if policy::zoom_pct_bounded(t.zoom_pct - 10) { t.zoom_pct -= 10; ws.tabs[ws.active_tab] = t; }
                }
            } else if act == "open_dialog" && has_tab {
                let kind = j_int(json::member(step, "kind"), ui_dialogs::DIALOG_FIND_REPLACE);
                var t = ws.tabs[ws.active_tab];
                ui_dialogs::open_dialog(t.overlay, kind);
                t.ribbon.dialog_open = true;
                ws.tabs[ws.active_tab] = t;
            } else if act == "open_pane" && has_tab {
                let pane = j_int(json::member(step, "pane"), ui_dialogs::PANE_REVIEW_COMMENTS);
                var t = ws.tabs[ws.active_tab];
                ui_dialogs::open_pane(t.overlay, pane);
                ws.tabs[ws.active_tab] = t;
            } else if act == "open_context_menu" && has_tab {
                let rx = j_int(json::member(step, "x"), 240);
                let ry = j_int(json::member(step, "y"), 220);
                var t = ws.tabs[ws.active_tab];
                cm_pending = true;
                cm_surf = t.surface;
                cm_rx = rx;
                cm_ry = ry;
                t.overlay.context_menu_open = true;
                ws.tabs[ws.active_tab] = t;
            } else if act == "dismiss_escape" && has_tab {
                var t = ws.tabs[ws.active_tab];
                ui_dialogs::dismiss_top_layer(t.overlay, t.ime_composing);
                if !t.overlay.context_menu_open { cm_pending = false; cm.open = false; }
                t.ribbon.dialog_open = t.overlay.active_dialog != ui_dialogs::DIALOG_NONE;
                ws.tabs[ws.active_tab] = t;
            } else if act == "switch_tab" {
                let idx = j_int(json::member(step, "index"), 0);
                switch_tab(ws, idx);
            } else if act == "toggle_theme" {
                ws.theme_mode = if ws.theme_mode == kgpui_theme::THEME_LIGHT { kgpui_theme::THEME_DARK } else { kgpui_theme::THEME_LIGHT };
            } else if act == "set_locale" {
                let loc, _ = json::as_string(json::member(step, "locale"));
                ws.locale = i18n::resolve_locale(loc);
            } else if act == "save" && has_tab {
                if !save_active_to_disk(ws, doc, sheet, calc, deck, md, pdoc) { ok_all = false; }
            } else if act == "export_pdf" && has_tab {
                let out_p, ok_p = json::as_string(json::member(step, "output"));
                if ok_p && out_p.len > 0 {
                    var pdf_bytes: u8[>..] = [];
                    var ok_ex = false;
                    let surf = ws.tabs[ws.active_tab].surface;
                    if surf == kgpui_theme::SURFACE_DOCUMENT {
                        ok_ex = writer::export_searchable_pdf(doc, pdf_bytes);
                    } else if surf == kgpui_theme::SURFACE_PDF {
                        ok_ex = pdf::export_organized_pdf(pdoc, pdf_bytes);
                    } else {
                        var tmp_doc = writer::WriterDocument { .. };
                        writer::doc_init(tmp_doc, "KOffice Export", "KOffice");
                        if surf == kgpui_theme::SURFACE_MARKDOWN {
                            writer::add_paragraph(tmp_doc, ws.md_source[..min(ws.md_source.len, 240)], 24);
                        } else {
                            writer::add_paragraph(tmp_doc, "KOffice Exported Document", 24);
                        }
                        ok_ex = writer::export_searchable_pdf(tmp_doc, pdf_bytes);
                    }
                    if ok_ex && write_file_atomic(out_p, pdf_bytes[..]) {
                        ws.last_pdf_export_bytes = pdf_bytes.len;
                    } else {
                        ok_all = false;
                    }
                }
            }
        }
    }
    }
    if md_dirty_parse { markdown::parse(ws.md_source[..], md); }
    if cm_pending { ui_context::open_for_surface(cm, cm_surf, cm_rx, cm_ry, ws.width, ws.height); }
    return ok_all;
}

// Render the active workspace tab's real loaded surface + any open modal dialog / pane / context menu.
fn render_active_frame(
    ws: const DesktopWorkspace&,
    frame: raster::Canvas&,
    doc: const writer::WriterDocument&,
    sheet: const xlsx::SpreadsheetModel&,
    deck: const pptx::PresentationDeck&,
    md: const markdown::MdDocument&,
    pdoc: const pdf::PdfDocument&,
    cm: const ui_context::ContextMenu&
) -> bool {
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    let t = ws.tabs[ws.active_tab];
    var ok = false;
    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        let spec = koffice_surface::DocumentSurfaceSpec {
            width: ws.width, height: ws.height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, show_ruler: true,
            show_review_pane: t.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS,
            contextual_tab: 0,
        };
        ok = koffice_surface::render_document_surface(frame, spec, doc);
    } else if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
        let spec = koffice_surface::SpreadsheetSurfaceSpec {
            width: ws.width, height: ws.height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, active_row: 0, active_col: 0,
            show_table_tab: false,
        };
        ok = koffice_surface::render_spreadsheet_surface(frame, spec, sheet);
    } else if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        let spec = koffice_surface::PresentationSurfaceSpec {
            width: ws.width, height: ws.height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, show_notes: true,
        };
        ok = koffice_surface::render_presentation_surface(frame, spec, deck);
    } else if t.surface == kgpui_theme::SURFACE_MARKDOWN {
        let spec = koffice_surface::MarkdownSurfaceSpec {
            width: ws.width, height: ws.height, theme_mode: ws.theme_mode,
            edit_mode: t.md_mode, split_ratio_pct: t.md_split_pct,
            ribbon_collapsed: t.ribbon.collapsed,
        };
        ok = koffice_surface::render_markdown_surface(frame, spec, md);
    } else {
        let spec = koffice_surface::PdfSurfaceSpec {
            width: ws.width, height: ws.height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, show_thumbnails: true,
        };
        ok = koffice_surface::render_pdf_surface(frame, spec, pdoc);
    }
    if !ok { return false; }
    koffice_surface::render_overlays(frame, ws.theme_mode, t.surface, ws.locale, t.overlay, cm);
    return true;
}

fn surface_name(s: i64) -> const u8[:] {
    if s == kgpui_theme::SURFACE_DOCUMENT { return "document"; }
    if s == kgpui_theme::SURFACE_SPREADSHEET { return "spreadsheet"; }
    if s == kgpui_theme::SURFACE_PRESENTATION { return "presentation"; }
    if s == kgpui_theme::SURFACE_MARKDOWN { return "markdown"; }
    return "pdf";
}

fn workspace_state_json(
    ws: const DesktopWorkspace&,
    doc: const writer::WriterDocument&,
    sheet: const xlsx::SpreadsheetModel&,
    deck: const pptx::PresentationDeck&,
    md: const markdown::MdDocument&,
    pdoc: const pdf::PdfDocument&,
    out: u8[>..]&) {
    out.clear();
    let has_tab = policy::tab_index_valid(ws.active_tab, ws.tabs.len);
    var open_cnt = 0;
    for t in ws.tabs { if t.open { open_cnt++; } }
    out.append("{\"ok\":true,\"activeTab\":"); format(out, ws.active_tab);
    out.append(",\"tabCount\":"); format(out, open_cnt);
    out.append(",\"eventsProcessed\":"); format(out, ws.events_processed);
    out.append(",\"theme\":\""); out.append(if ws.theme_mode == kgpui_theme::THEME_DARK { "dark" } else { "light" });
    out.append("\",\"locale\":\""); out.append(if ws.locale == i18n::LOCALE_EN_US { "en-US" } else { "zh-CN" });
    out.append("\",\"lastPdfExportBytes\":"); format(out, ws.last_pdf_export_bytes);
    if has_tab {
        let t = ws.tabs[ws.active_tab];
        var pj: u8[>..] = []; json::format_string(pj, t.path[..]);
        out.append(",\"surface\":\""); out.append(surface_name(t.surface));
        out.append("\",\"path\":"); out.append(pj[..]);
        out.append(",\"dirty\":"); out.append(if t.dirty { "true" } else { "false" });
        out.append(",\"contentGen\":"); format(out, t.content_gen);
        out.append(",\"savedGen\":"); format(out, t.saved_gen);
        out.append(",\"undoDepth\":"); format(out, t.undo_depth);
        out.append(",\"redoDepth\":"); format(out, t.redo_depth);
        out.append(",\"saveCount\":"); format(out, t.save_count);
        out.append(",\"zoomPct\":"); format(out, t.zoom_pct);
        out.append(",\"dialog\":"); format(out, t.overlay.active_dialog);
        out.append(",\"pane\":"); format(out, t.overlay.active_pane);
        out.append(",\"docBlocks\":"); format(out, doc.blocks.len);
        out.append(",\"deckSlides\":"); format(out, deck.slides.len);
        out.append(",\"mdBytes\":"); format(out, ws.md_source.len);
        out.append(",\"pdfPages\":"); format(out, pdoc.pages.len);
        out.append(",\"pdfAnnotations\":"); format(out, pdoc.annotations.len);
        out.append(",\"pdfRotation0\":"); format(out, if pdoc.pages.len > 0 { pdoc.pages[0].rotation_deg } else { 0 });
    }
    out.append("}");
}
