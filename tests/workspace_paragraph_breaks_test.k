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

// An unsupported structural edit must leave the previous selection, pending
// redo branch and disk revision available in the same desktop session.
fn test_rejected_word_join_does_not_disturb_history_or_selection() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("word-breaks-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/段落.docx");
    var book = opc::Book { .. };
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let source = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",
        "<w:p><w:r><w:t>AB</w:t></w:r></w:p><w:tbl><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>",
        "<w:p><w:r><w:t>CD</w:t></w:r></w:p></w:body></w:document>");
    assert(opc::set_part(book,"word/document.xml",source[..]));
    var original: u8[>..] = [];
    assert(opc::save_book(book,original) && write_file_atomic(path[..],original[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    let prepare = """
    [
        {"action":"select_text","paragraph":2,"start":0,"end":0},
        {"action":"input","type":"key","key":"Enter","mods":0},
        {"action":"shortcut","key":"z","mods":1}
    ]
    """;
    assert(koffice_workspace::exec_script_json(ws,prepare,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(doc.blocks.len == 3 && ws.tabs[0].redo_depth == 1);
    let generation = ws.tabs[0].content_gen;
    let deny = """[{"action":"input","type":"key","key":"Backspace","mods":0}]""";
    assert(!koffice_workspace::exec_script_json(ws,deny,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].caret_paragraph == 2 && ws.tabs[0].anchor_byte == 0 && ws.tabs[0].caret_byte == 0);
    assert(ws.tabs[0].undo_depth == 0 && ws.tabs[0].redo_depth == 1 && !ws.tabs[0].dirty);
    assert(ws.tabs[0].content_gen == generation && ws.tabs[0].save_count == 0 && doc.blocks.len == 3);
    let redo = """[{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws,redo,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].caret_paragraph == 3 && doc.blocks.len == 4 && doc.blocks[1].text_len == 0);
    assert(ws.tabs[0].undo_depth == 1 && ws.tabs[0].redo_depth == 0 && ws.tabs[0].dirty);
    var untouched: u8[>..] = [];
    assert(read_file(path[..],untouched) && untouched[..] == original[..]);
}
