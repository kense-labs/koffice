import std;
import os;
import kgpui;
import koffice_docx;
import koffice_formula;
import koffice_markdown;
import koffice_opc;
import koffice_pdf;
import koffice_pptx;
import koffice_surface;
import koffice_ui;
import koffice_xlsx;

fn native_grid_key(key: const u8[:], mods: i64) -> kgpui_input::UiEvent {
    var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, mods: mods, .. };
    ev.key.append(key);
    return ev;
}

fn test_native_grid_shift_fill_clear_undo() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-grid-keys-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/grid.xlsx");
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw) && write_file_atomic(path[..], raw[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    let seed = """[{"action":"paste_range","row":0,"col":0,"text":"2\t3\n5\t7"},{"action":"paste_range","row":2,"col":3,"text":"=A1+$A$1"}]""";
    assert(koffice_workspace::exec_script_json(ws, seed, doc, sheet, calc, deck, md, pdoc, cm));
    let down = native_grid_key("ArrowDown", kgpui_input::MOD_SHIFT);
    let up = native_grid_key("ArrowUp", kgpui_input::MOD_SHIFT);
    let right = native_grid_key("ArrowRight", kgpui_input::MOD_SHIFT);
    let fill_down = native_grid_key("d", kgpui_input::MOD_CMD);
    let fill_right = native_grid_key("r", kgpui_input::MOD_CMD);
    let clear = native_grid_key("Backspace", 0);
    let undo = native_grid_key("z", kgpui_input::MOD_CMD);

    // D3:D4 translates the relative row. D3:E3 translates the column.
    assert(koffice_workspace::dispatch_ui_event(ws, down, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].active_row == 2 && ws.tabs[0].range_row == 3 && ws.tabs[0].undo_depth == 2);
    assert(koffice_workspace::dispatch_ui_event(ws, fill_down, doc, sheet, calc, deck, md, pdoc, cm));
    assert(formula::eval_coord(calc, 0, 3, 3, 0).num == 7.0);
    assert(koffice_workspace::dispatch_ui_event(ws, up, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, right, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].range_row == 2 && ws.tabs[0].active_col == 3 && ws.tabs[0].range_col == 4);
    assert(koffice_workspace::dispatch_ui_event(ws, fill_right, doc, sheet, calc, deck, md, pdoc, cm));
    assert(formula::eval_coord(calc, 0, 2, 4, 0).num == 5.0);
    assert(koffice_workspace::dispatch_ui_event(ws, clear, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].undo_depth == 5);
    assert(formula::eval_coord(calc, 0, 2, 3, 0).kind == formula::VAL_BLANK);
    assert(formula::eval_coord(calc, 0, 2, 4, 0).kind == formula::VAL_BLANK);
    assert(formula::eval_coord(calc, 0, 3, 3, 0).num == 7.0);
    assert(koffice_workspace::dispatch_ui_event(ws, undo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].undo_depth == 4 && ws.tabs[0].redo_depth == 1);
    assert(formula::eval_coord(calc, 0, 2, 3, 0).num == 4.0);
    assert(formula::eval_coord(calc, 0, 2, 4, 0).num == 5.0);
}

fn test_native_grid_copy_quoted_tsv_roundtrip() {
    var calc = formula::Workbook { sheet_count: 1, .. };
    let text = "\"甲\t\"\"乙\"\"\"\t\"上\n下\"\n'007\t'=A1";
    assert(xlsx_range::apply(calc, 0, 0, 0, 2, 2, xlsx_range::PASTE, text));
    let tab = koffice_workspace::TabEntry { active_sheet: 0, active_row: 0, active_col: 0, range_row: 1, range_col: 1, .. };
    var copied: u8[>..] = [];
    assert(koffice_workspace::copy_grid(calc, tab, copied));
    assert(copied[..] == text);
    assert(xlsx_range::apply(calc, 0, 3, 3, 2, 2, xlsx_range::PASTE, copied[..]));
    assert(formula::eval_coord(calc, 0, 3, 3, 0).text[..] == "甲\t\"乙\"");
    assert(formula::eval_coord(calc, 0, 3, 4, 0).text[..] == "上\n下");
    assert(formula::eval_coord(calc, 0, 4, 3, 0).text[..] == "007");
    assert(formula::eval_coord(calc, 0, 4, 4, 0).text[..] == "=A1");
}
