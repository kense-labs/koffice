import std;
import os;
import koffice_opc;
import koffice_raster;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn review_native_key(key: const u8[:], mods: i64) -> kgpui_input::UiEvent {
    var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, mods: mods, .. };
    ev.key.append(key);
    return ev;
}

fn review_native_text(kind: i64, text: const u8[:]) -> kgpui_input::UiEvent {
    var ev = kgpui_input::UiEvent { kind: kind, .. };
    ev.text.append(text);
    return ev;
}

fn test_workspace_docx_review_native_input_save_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-review-", folder));
    let path = str(folder[..], "/审阅记录.docx");
    let body = "正文 <年度计划> & 预算";
    let comment = "请核对 <预算> & 日期";
    let reply = "已核对，日期无误。";
    var blank: u8[>..] = [];
    assert(markup::create_blank_docx(blank, body));
    assert(write_file_atomic(path[..], blank[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 800, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    assert(doc.blocks.len == 1 && doc.text_pool[..] == body);
    assert(ws.tabs[0].overlay.active_pane == ui_dialogs::PANE_NONE);

    // These are KGPUI key masks and logical window positions, not editor commands.
    let open = review_native_key("m", kgpui_input::MOD_CMD | kgpui_input::MOD_ALT);
    let save = review_native_key("s", kgpui_input::MOD_CMD);
    let enter = review_native_key("Enter", 0);
    let input = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 1000, y: 712, .. };
    let post = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 1234, y: 750, .. };
    let card = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 1050, y: 220, .. };
    let resolve = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 1130, y: 750, .. };
    let close = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 1258, y: 134, .. };
    assert(koffice_workspace::dispatch_ui_event(ws, open, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS);
    assert(koffice_workspace::dispatch_ui_event(ws, input, doc, sheet, calc, deck, md, pdoc, cm));
    let pre = review_native_text(kgpui_input::EVT_IME_PREEDIT, "qinghedui");
    let cancel = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_CANCEL, .. };
    assert(koffice_workspace::dispatch_ui_event(ws, pre, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].review.composing && ws.tabs[0].review.preedit[..] == "qinghedui");
    assert(koffice_workspace::dispatch_ui_event(ws, enter, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, cancel, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[0].review.composing && ws.tabs[0].review.draft.len == 0);
    assert(koffice_workspace::dispatch_ui_event(ws, pre, doc, sheet, calc, deck, md, pdoc, cm));
    let commit = review_native_text(kgpui_input::EVT_IME_COMMIT, comment);
    assert(koffice_workspace::dispatch_ui_event(ws, commit, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].review.draft[..] == comment && !ws.tabs[0].review.composing);
    assert(!ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0 && doc.comments.len == 0);
    assert(doc.text_pool[..] == body && doc.blocks.len == 1);
    assert(koffice_workspace::dispatch_ui_event(ws, post, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1 && ws.tabs[0].review.draft.len == 0);
    assert(doc.comments.len == 1 && doc.comments[0].text[..] == comment);
    assert(doc.comments[0].anchor_path[..] == "/body/p[1]" && !doc.comments[0].resolved);
    let id = doc.comments[0].id;

    var frame = raster::Canvas { .. };
    assert(koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, card, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].review.active_id == id && ws.tabs[0].review.focused);
    let response = review_native_text(kgpui_input::EVT_IME_COMMIT, reply);
    assert(koffice_workspace::dispatch_ui_event(ws, response, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, enter, doc, sheet, calc, deck, md, pdoc, cm));
    assert(doc.replies.len == 1 && doc.replies[0].comment_id == id && doc.replies[0].text[..] == reply);
    assert(koffice_workspace::dispatch_ui_event(ws, resolve, doc, sheet, calc, deck, md, pdoc, cm));
    assert(doc.comments[0].resolved && ws.tabs[0].undo_depth == 3 && doc.text_pool[..] == body);
    assert(koffice_workspace::dispatch_ui_event(ws, save, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].save_count == 1);

    // A fresh disk load reconstructs the conversation, independently of the first tab's history.
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    assert(doc.comments.len == 1 && doc.comments[0].id == id && doc.comments[0].resolved);
    assert(doc.comments[0].text[..] == comment && doc.comments[0].author.len > 0);
    assert(doc.replies.len == 1 && doc.replies[0].comment_id == id && doc.replies[0].text[..] == reply);
    assert(doc.text_pool[..] == body && doc.blocks.len == 1);
    assert(koffice_workspace::dispatch_ui_event(ws, open, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, card, doc, sheet, calc, deck, md, pdoc, cm));
    // The second open file adds a bottom tab bar below the editor and status bar.
    let height = koffice_workspace::editor_height(ws);
    assert(height < ws.height && ws.tabs[1].review.active_id == id);
    let reopen = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 1130, y: height-50, .. };
    assert(koffice_workspace::dispatch_ui_event(ws, reopen, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!doc.comments[0].resolved && ws.tabs[1].dirty && ws.tabs[1].undo_depth == 1);
    assert(koffice_workspace::dispatch_ui_event(ws, close, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[1].overlay.active_pane == ui_dialogs::PANE_NONE);
    assert(koffice_workspace::dispatch_ui_event(ws, save, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[1].dirty && ws.tabs[1].save_count == 1);

    var bytes: u8[>..] = [];
    var final_doc = writer::WriterDocument { .. };
    assert(read_file(path[..], bytes) && koffice_workspace::load_docx_into_writer(bytes[..], final_doc));
    assert(final_doc.blocks.len == 1 && final_doc.text_pool[..] == body);
    assert(final_doc.comments.len == 1 && final_doc.comments[0].id == id && !final_doc.comments[0].resolved);
    assert(final_doc.comments[0].text[..] == comment && final_doc.comments[0].anchor_path[..] == "/body/p[1]");
    assert(final_doc.replies.len == 1 && final_doc.replies[0].comment_id == id && final_doc.replies[0].text[..] == reply);
    assert(os::remove_dir_all(folder[..]));
}
