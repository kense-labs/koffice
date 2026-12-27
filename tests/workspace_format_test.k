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

// Selecting graphemes 1..3 covers the decomposed e-acute and emoji.
// The corresponding decoded byte range starts at 3 and has length 7.
const FORMAT_BODY: const u8[:] = "甲é😀&尾";

fn write_format_fixture(path: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes, FORMAT_BODY));
    assert(write_file_atomic(path, bytes[..]));
}

fn check_workspace_format(ws: const koffice_workspace::DesktopWorkspace&, doc: const writer::WriterDocument&,
    deck: const pptx::PresentationDeck&, pdf_doc: const pdf::PdfDocument&, flags: i64) {
    assert(doc.blocks.len == 1 && doc.text_pool[..] == FORMAT_BODY);
    var bytes: u8[>..] = [];
    assert(koffice_workspace::serialize(ws, ws.tabs[ws.active_tab], deck, pdf_doc, bytes));
    var book = opc::Book { .. };
    var spans: docx_format::Span[>..] = [];
    assert(opc::open(bytes[..], book) && docx_format::read(book, spans));
    if flags == 0 { assert(spans.len == 0); return; }
    assert(spans.len == 1 && spans[0].paragraph == 1);
    assert(spans[0].first == 3 && spans[0].count == 7 && spans[0].flags == flags);
}

fn test_workspace_format_selection_toggle_history_save_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-format-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/格式.docx");
    write_format_fixture(path[..]);
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 0);
    let bold = """
    [
        {"action":"select_text","paragraph":1,"start":3,"end":1},
        {"action":"format_text","style":"bold","enabled":true}
    ]
    """;
    let undo = """[{"action":"shortcut","key":"z","mods":1}]""";
    let redo = """[{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws, bold, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1);
    check_workspace_format(ws, doc, deck, pdf_doc, 1);
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].redo_depth == 1);
    check_workspace_format(ws, doc, deck, pdf_doc, 0);
    assert(koffice_workspace::exec_script_json(ws, redo, doc, sheet, calc, deck, md, pdf_doc, cm));
    check_workspace_format(ws, doc, deck, pdf_doc, 1);
    let all_styles = """
    [
        {"action":"select_text","paragraph":1,"start":1,"end":3},
        {"action":"format_text","style":"italic","enabled":true},
        {"action":"format_text","style":"underline"},
        {"action":"format_text","style":"strike","enabled":true}
    ]
    """;
    assert(koffice_workspace::exec_script_json(ws, all_styles, doc, sheet, calc, deck, md, pdf_doc, cm));
    check_workspace_format(ws, doc, deck, pdf_doc, 15);
    let disable = """
    [
        {"action":"format_text","style":"italic","enabled":false},
        {"action":"format_text","style":"strike"},
        {"action":"save"}
    ]
    """;
    assert(koffice_workspace::exec_script_json(ws, disable, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].save_count == 1);
    check_workspace_format(ws, doc, deck, pdf_doc, 5);
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(ws.tabs[0].dirty);
    check_workspace_format(ws, doc, deck, pdf_doc, 13);
    assert(koffice_workspace::exec_script_json(ws, redo, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(!ws.tabs[0].dirty);
    check_workspace_format(ws, doc, deck, pdf_doc, 5);
    var fresh = koffice_workspace::DesktopWorkspace { .. };
    assert(koffice_workspace::open_tab_from_disk(fresh, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 0);
    check_workspace_format(fresh, doc, deck, pdf_doc, 5);
    let toggle = """
    [
        {"action":"select_text","paragraph":1,"start":1,"end":3},
        {"action":"format_text","style":"bold"}
    ]
    """;
    assert(koffice_workspace::exec_script_json(fresh, toggle, doc, sheet, calc, deck, md, pdf_doc, cm));
    check_workspace_format(fresh, doc, deck, pdf_doc, 4);
}

fn submit_format_request(host: room_host::Host&, token: const u8[:], id: const u8[:], text: const u8[:]) -> u8[>..] {
    var event = room::Event { kind: room::FORMAT, row: 1, col: 3, delta: 7, .. };
    event.id.append(id);
    event.actor.append("Owner");
    var line: u8[>..] = [];
    room::encode_event(event, text, line);
    let packet = str(token, "\n", host.document[..], "\n", host.room_id[..], "\n", line[..]);
    var response: u8[>..] = [];
    return str(room_host::respond(host, packet[..], response));
}

fn test_workspace_format_room_permissions_and_replay() {
    assert(room::FORMAT == 13);
    assert(room::can_submit(room::OWNER, room::FORMAT, false));
    assert(room::can_submit(collab::MODE_EDIT, room::FORMAT, false));
    assert(!room::can_submit(collab::MODE_COMMENT, room::FORMAT, false));
    assert(!room::can_submit(collab::MODE_VIEW, room::FORMAT, false));
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-format-room-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/seed.docx");
    let journal = str(folder[..], "/room.log");
    let config = str(folder[..], "/members.json");
    write_format_fixture(path[..]);
    let members = """
    [
        {"actor":"Owner","role":"owner","token":"owner-test-token"},
        {"actor":"Editor","role":"edit","token":"editor-test-token"},
        {"actor":"Reviewer","role":"comment","token":"reviewer-test-token"},
        {"actor":"Viewer","role":"view","token":"viewer-test-token"}
    ]
    """;
    assert(write_file_atomic(config[..], members));
    var host = room_host::Host { .. };
    assert(room_host::init(host, path[..], journal[..], config[..]));
    let before = str(host.log[..]);
    assert(submit_format_request(host, "reviewer-test-token", "a", "11")[..] == "permission_denied");
    assert(submit_format_request(host, "viewer-test-token", "b", "11")[..] == "permission_denied");
    assert(submit_format_request(host, "editor-test-token", "c", "51").len > 0);
    var disk: u8[>..] = [];
    assert(read_file(journal[..], disk) && disk[..] == before[..]);
    assert(host.events.len == 0 && host.log[..] == before[..]);
    assert(submit_format_request(host, "editor-test-token", "d", "11").len == 0);
    assert(submit_format_request(host, "editor-test-token", "d", "11").len == 0);
    assert(host.events.len == 1 && host.events[0].actor[..] == "Editor");
    var restarted = room_host::Host { .. };
    assert(room_host::init(restarted, path[..], journal[..], config[..]));
    assert(restarted.events.len == 1);
    let line = restarted.log[restarted.offsets[0]..restarted.offsets[1]-1];
    var e = room::Event { .. };
    var text: u8[>..] = [];
    assert(room::decode_event(line, e, text) && text[..] == "11");
    assert(e.kind == room::FORMAT && e.row == 1 && e.col == 3 && e.delta == 7);
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 0);
    assert(koffice_workspace::init_room(ws, 0));
    assert(koffice_workspace::apply_room_event(ws, doc, sheet, calc, deck, md, pdf_doc, e, text[..]));
    assert(ws.session.revision == 1 && ws.tabs[0].undo_depth == 0);
    check_workspace_format(ws, doc, deck, pdf_doc, 1);
}
