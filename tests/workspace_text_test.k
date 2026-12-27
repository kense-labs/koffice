import std;
import os;
import koffice_opc;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn text_key(key: const u8[:], mods: i64) -> kgpui_input::UiEvent {
    var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, mods: mods, .. };
    ev.key.append(key);
    return ev;
}

fn text_at(doc: const writer::WriterDocument&, i: i64) -> const u8[:] {
    let para = doc.blocks[i];
    return doc.text_pool[para.text_off..para.text_off + para.text_len];
}

fn test_workspace_docx_selection_splice_review_history_and_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-selection-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/选区编辑.docx");
    // The second grapheme consists of an ASCII e and a combining acute accent.
    let body = "甲é终";
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes, body));
    assert(write_file_atomic(path[..], bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);

    let select = """[{"action":"select_text","paragraph":1,"start":1,"end":2}]""";
    assert(koffice_workspace::exec_script_json(ws, select, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0);
    let change = """[{"action":"type_text","text":"本期 & <价格>"}]""";
    assert(koffice_workspace::exec_script_json(ws, change, doc, sheet, calc, deck, md, pdoc, cm));
    assert(doc.blocks.len == 1 && text_at(doc, 0) == "甲本期 & <价格>终");
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1);
    let undo = """[{"action":"shortcut","key":"z","mods":1}]""";
    let redo_save = """[{"action":"shortcut","key":"z","mods":3},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(text_at(doc, 0) == body && !ws.tabs[0].dirty && ws.tabs[0].redo_depth == 1);
    assert(koffice_workspace::exec_script_json(ws, redo_save, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].save_count == 1);
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    assert(doc.blocks.len == 1 && text_at(doc, 0) == "甲本期 & <价格>终");

    // An appended paragraph must exist before its comment and local edit.
    // Only occurrences present at replace_all time should change.
    let changes = """
    [
        {"action":"type_text","text":"本期附表"},
        {"action":"add_comment","paragraph":2,"author":"高宁","text":"检查本期"},
        {"action":"select_text","paragraph":2,"start":2,"end":4},
        {"action":"type_text","text":"预算"},
        {"action":"replace_all","find":"本期","replace":"下期"},
        {"action":"type_text","text":"本期后记"},
        {"action":"save"}
    ]
    """;
    assert(koffice_workspace::exec_script_json(ws, changes, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[1].dirty && ws.tabs[1].undo_depth == 5);
    assert(doc.blocks.len == 3 && text_at(doc, 0) == "甲下期 & <价格>终");
    assert(text_at(doc, 1) == "下期预算" && text_at(doc, 2) == "本期后记");
    assert(doc.comments.len == 1 && doc.comments[0].anchor_path[..] == "/body/p[2]");
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(doc.blocks.len == 2 && text_at(doc, 1) == "下期预算");
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(text_at(doc, 0) == "甲本期 & <价格>终" && text_at(doc, 1) == "本期预算");
    let redo_both = """[{"action":"shortcut","key":"z","mods":3},{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws, redo_both, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[1].dirty && doc.blocks.len == 3 && text_at(doc, 2) == "本期后记");

    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 2);
    assert(doc.blocks.len == 3 && text_at(doc, 0) == "甲下期 & <价格>终");
    assert(text_at(doc, 1) == "下期预算" && text_at(doc, 2) == "本期后记");
    assert(doc.comments.len == 1 && doc.comments[0].anchor_path[..] == "/body/p[2]");
    assert(doc.comments[0].text[..] == "检查本期" && doc.comments[0].author[..] == "高宁");
    var saved: u8[>..] = [];
    assert(read_file(path[..], saved));
    var book = opc::Book { .. };
    assert(opc::open(saved[..], book));
    let xml = opc::read(book, "word/document.xml");
    assert(find(xml, "&amp;") >= 0 && find(xml, "&lt;价格") >= 0);
    assert(find(xml, "<w:commentRangeStart") >= 0 && find(xml, "<w:commentReference") >= 0);

    let absent = """[{"action":"replace_all","find":"不存在的文本","replace":"错误"}]""";
    assert(koffice_workspace::exec_script_json(ws, absent, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[2].dirty && ws.tabs[2].undo_depth == 0 && ws.tabs[2].content_gen == 0);
    let invalid: const u8[:][3] = [
        """[{"action":"select_text","paragraph":0,"start":0,"end":1}]""",
        """[{"action":"select_text","paragraph":2,"start":-1,"end":0}]""",
        """[{"action":"select_text","paragraph":3,"start":1,"end":5},{"action":"type_text","text":"错误"},{"action":"save"}]"""
    ];
    for bad in invalid {
        assert(!koffice_workspace::exec_script_json(ws, bad, doc, sheet, calc, deck, md, pdoc, cm));
        assert(!ws.tabs[2].dirty && ws.tabs[2].undo_depth == 0 && ws.tabs[2].save_count == 0);
    }
    var unchanged: u8[>..] = [];
    assert(read_file(path[..], unchanged) && unchanged[..] == saved[..]);
}

fn test_workspace_docx_native_selection_backspace_and_ime() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-text-events-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/输入.docx");
    let body = "甲é乙";
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes, body));
    assert(write_file_atomic(path[..], bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    let caret = """[{"action":"select_text","paragraph":1,"start":2,"end":2}]""";
    assert(koffice_workspace::exec_script_json(ws, caret, doc, sheet, calc, deck, md, pdoc, cm));
    let left = text_key("ArrowLeft", 0);
    let right = text_key("ArrowRight", 0);
    let extend = text_key("ArrowRight", kgpui_input::MOD_SHIFT);
    let reverse = text_key("ArrowLeft", kgpui_input::MOD_SHIFT);
    let erase = text_key("Backspace", 0);
    assert(koffice_workspace::dispatch_ui_event(ws, left, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].caret_byte == 3 && ws.tabs[0].anchor_byte == 3);
    assert(koffice_workspace::dispatch_ui_event(ws, extend, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].caret_byte == 6 && ws.tabs[0].anchor_byte == 3);
    var pre = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_PREEDIT, .. };
    pre.text.append("xin");
    let cancel = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_CANCEL, .. };
    var commit = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_COMMIT, .. };
    commit.text.append("新");
    assert(koffice_workspace::dispatch_ui_event(ws, pre, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].ime_composing && !ws.tabs[0].dirty && text_at(doc, 0) == body);
    assert(koffice_workspace::dispatch_ui_event(ws, cancel, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[0].ime_composing && ws.tabs[0].undo_depth == 0 && text_at(doc, 0) == body);
    assert(koffice_workspace::dispatch_ui_event(ws, pre, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, commit, doc, sheet, calc, deck, md, pdoc, cm));
    assert(doc.blocks.len == 1 && text_at(doc, 0) == "甲新乙" && ws.tabs[0].undo_depth == 1);
    assert(!ws.tabs[0].ime_composing && ws.tabs[0].caret_byte == 6 && ws.tabs[0].anchor_byte == 6);
    assert(koffice_workspace::dispatch_ui_event(ws, reverse, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, erase, doc, sheet, calc, deck, md, pdoc, cm));
    assert(text_at(doc, 0) == "甲乙" && ws.tabs[0].undo_depth == 2);
    assert(koffice_workspace::dispatch_ui_event(ws, right, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, erase, doc, sheet, calc, deck, md, pdoc, cm));
    assert(text_at(doc, 0) == "甲" && ws.tabs[0].undo_depth == 3);
    let save = text_key("s", kgpui_input::MOD_CMD);
    assert(koffice_workspace::dispatch_ui_event(ws, save, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    assert(doc.blocks.len == 1 && text_at(doc, 0) == "甲");
}

fn test_docx_find_dialog_captures_input_and_replaces_after_tab() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-find-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/查找.docx");
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes,"本期 本期") && write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
    let open = text_key("f",kgpui_input::MOD_CMD);
    let enter = text_key("Enter",0);
    let tab = text_key("Tab",0);
    var query = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_COMMIT, .. };
    query.text.append("本期");
    var replace = kgpui_input::UiEvent { kind: kgpui_input::EVT_TEXT_INPUT, .. };
    replace.text.append("下期");
    assert(koffice_workspace::dispatch_ui_event(ws,open,doc,sheet,calc,deck,md,pdoc,cm));
    assert(koffice_workspace::dispatch_ui_event(ws,query,doc,sheet,calc,deck,md,pdoc,cm));
    assert(koffice_workspace::dispatch_ui_event(ws,enter,doc,sheet,calc,deck,md,pdoc,cm));
    assert(ws.tabs[0].anchor_byte == 0 && ws.tabs[0].caret_byte == 6 && !ws.tabs[0].dirty);
    assert(koffice_workspace::dispatch_ui_event(ws,open,doc,sheet,calc,deck,md,pdoc,cm));
    assert(koffice_workspace::dispatch_ui_event(ws,tab,doc,sheet,calc,deck,md,pdoc,cm));
    assert(koffice_workspace::dispatch_ui_event(ws,replace,doc,sheet,calc,deck,md,pdoc,cm));
    assert(koffice_workspace::dispatch_ui_event(ws,enter,doc,sheet,calc,deck,md,pdoc,cm));
    assert(doc.blocks.len == 1 && text_at(doc,0) == "下期 下期");
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1);
}
