import std;
import os;
import koffice_collab;
import koffice_docx;
import koffice_formula;
import koffice_markdown;
import koffice_opc;
import koffice_pdf;
import koffice_pptx;
import koffice_surface;
import koffice_ui;
import koffice_xlsx;

fn test_workspace_xlsx_paste_fill_history_and_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-workspace-range-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/销售.xlsx");
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw) && write_file_atomic(path[..], raw[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 0);

    // Paste B2:C3 and fill D2:E3. Each rectangle should occupy one undo step.
    let paste = """[{"action":"paste_range","row":1,"col":1,"text":"1\t2\r\n3\t4\r\n"}]""";
    let fill = """[{"action":"fill_range","row":1,"col":3,"rows":2,"cols":2,"text":"=B2+$B$2"}]""";
    let undo = """[{"action":"shortcut","key":"z","mods":1}]""";
    let redo = """[{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws, paste, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(ws.tabs[0].undo_depth == 1 && calc.cells.len == 4 && ws.tabs[0].dirty);
    assert(formula::find_cell(calc, 0, 0, 0) < 0);
    assert(formula::eval_coord(calc, 0, 1, 1, 0).num == 1.0);
    assert(formula::eval_coord(calc, 0, 2, 2, 0).num == 4.0);
    assert(koffice_workspace::exec_script_json(ws, fill, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(ws.tabs[0].undo_depth == 2 && calc.cells.len == 8);
    assert(formula::eval_coord(calc, 0, 1, 3, 0).num == 2.0);
    assert(formula::eval_coord(calc, 0, 2, 4, 0).num == 5.0);
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(calc.cells.len == 4 && formula::find_cell(calc, 0, 2, 4) < 0 && ws.tabs[0].redo_depth == 1);
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(calc.cells.len == 0 && !ws.tabs[0].dirty && ws.tabs[0].redo_depth == 2);
    assert(koffice_workspace::exec_script_json(ws, redo, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(koffice_workspace::exec_script_json(ws, redo, doc, sheet, calc, deck, md, pdf_doc, cm));
    let save = """[{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, save, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].save_count == 1);

    // A subsequent range writes a number and clears a value. Dependencies
    // outside the new rectangle must be recalculated and persisted as well.
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 1);
    assert(calc.cells.len == 8 && formula::eval_coord(calc, 0, 2, 4, 0).num == 5.0);
    let update = """[{"action":"paste_range","row":1,"col":1,"text":"9\t"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, update, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(!ws.tabs[1].dirty && ws.tabs[1].undo_depth == 1);
    assert(formula::eval_coord(calc, 0, 1, 2, 0).kind == formula::VAL_BLANK);
    assert(formula::eval_coord(calc, 0, 2, 4, 0).num == 13.0);
    var saved: u8[>..] = [];
    var book = opc::Book { .. };
    assert(read_file(path[..], saved) && opc::open(saved[..], book));
    let xml = opc::read(book, "xl/worksheets/sheet1.xml");
    assert(find(xml, "<f>B2+$B$2</f><v>18</v>") >= 0);
    assert(find(xml, "<f>C3+$B$2</f><v>13</v>") >= 0);
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 2);
    assert(formula::eval_coord(calc, 0, 1, 2, 0).kind == formula::VAL_BLANK);
    assert(formula::eval_coord(calc, 0, 2, 3, 0).num == 12.0);
    assert(formula::eval_coord(calc, 0, 2, 4, 0).num == 13.0);

    let invalid: const u8[:][3] = [
        """[{"action":"paste_range","row":1,"col":1,"text":"20\t30\n40"},{"action":"save"}]""",
        """[{"action":"fill_range","row":1,"col":1,"rows":2,"cols":2,"text":"=XFD1"}]""",
        """[{"action":"fill_range","row":1,"col":1,"rows":32,"cols":33,"text":"0"}]"""
    ];
    for bad in invalid {
        assert(!koffice_workspace::exec_script_json(ws, bad, doc, sheet, calc, deck, md, pdf_doc, cm));
        assert(!ws.tabs[2].dirty && ws.tabs[2].undo_depth == 0 && ws.tabs[2].content_gen == 0);
        assert(formula::eval_coord(calc, 0, 1, 1, 0).num == 9.0);
    }
    var disk: u8[>..] = [];
    assert(read_file(path[..], disk) && disk[..] == saved[..]);
}

fn sheet_range_request(host: room_host::Host&, token: const u8[:], event: room::Event, text: const u8[:]) -> u8[>..] {
    var payload: u8[>..] = [];
    room::encode_event(event, text, payload);
    let packet = str(token, "\n", host.document[..], "\n", host.room_id[..], "\n", payload[..]);
    var response: u8[>..] = [];
    return str(room_host::respond(host, packet[..], response));
}

fn test_workspace_range_room_roles_overlap_and_replay() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-range-roles-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/original.xlsx");
    let log = str(folder[..], "/room.log");
    let config = str(folder[..], "/members.json");
    let members = """
    [
        {"actor":"Owner","role":"owner","token":"range-owner-test"},
        {"actor":"Editor","role":"edit","token":"range-editor-test"},
        {"actor":"Reader","role":"view","token":"range-reader-test"},
        {"actor":"Reviewer","role":"comment","token":"range-review-test"}
    ]
    """;
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw) && write_file_atomic(path[..], raw[..]));
    assert(write_file_atomic(config[..], members));
    var host = room_host::Host { .. };
    assert(room_host::init(host, path[..], log[..], config[..]));
    // Both operations span 2x2. The authenticated role determines the actor.
    var paste = room::Event { kind: room::PASTE, row: 1, col: 1, delta: 1026, .. };
    paste.id.append("range-paste");
    paste.actor.append("Owner");
    var fill = room::Event { kind: room::FILL, row: 2, col: 2, delta: 1026, .. };
    fill.id.append("range-fill");
    let tsv = "1\t2\n3\t4";
    let before = str(host.log[..]);
    let denied: const u8[:][2] = ["range-review-test", "range-reader-test"];
    for token in denied {
        assert(sheet_range_request(host, token, paste, tsv)[..] == "permission_denied");
        assert(sheet_range_request(host, token, fill, "5")[..] == "permission_denied");
    }
    assert(host.events.len == 0 && host.log[..] == before[..]);
    assert(sheet_range_request(host, "range-editor-test", paste, tsv)[..] == "");
    assert(host.events.len == 1 && host.events[0].actor[..] == "Editor");
    let first = str(host.log[..]);
    // C3:D4 intersects B2:C3 at exactly one cell, even though the anchors differ.
    assert(sheet_range_request(host, "range-owner-test", fill, "5")[..] == "revision_conflict");
    var single = room::Event { kind: koffice_workspace::EDIT_NUMBER, row: 2, col: 2, .. };
    single.id.append("single-cell");
    assert(sheet_range_request(host, "range-editor-test", single, "99")[..] == "revision_conflict");
    assert(host.events.len == 1 && host.log[..] == first[..]);
    fill.rev = 1;
    fill.row = 1;
    fill.col = 3;
    assert(sheet_range_request(host, "range-owner-test", fill, "=B2+$B$2")[..] == "");
    assert(host.events.len == 2 && host.events[1].actor[..] == "Owner");
    var restored = room_host::Host { .. };
    assert(room_host::init(restored, path[..], log[..], config[..]));
    assert(restored.events.len == 2 && restored.log[..] == host.log[..]);
    assert(sheet_range_request(restored, "range-editor-test", paste, tsv)[..] == "");
    assert(restored.events.len == 2 && restored.log[..] == host.log[..]);
    var disk: u8[>..] = [];
    assert(read_file(path[..], disk) && disk[..] == raw[..]);
}
