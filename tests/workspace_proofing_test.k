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

fn test_word_language_is_a_single_local_edit() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("word-proofing-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/段落.docx");
    var book = opc::Book { .. };
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let source = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",
        "<w:p><w:r><w:t>合同A</w:t></w:r></w:p><w:tbl><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>",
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

    assert(!koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"en-US"));
    let prepare = """[{"action":"select_text","paragraph":1,"start":3,"end":1}]""";
    assert(koffice_workspace::exec_script_json(ws,prepare,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(!koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"en_US"));
    ws.session.port = 9000;
    assert(!koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"en-US"));
    ws.session.port = 0;
    ws.tabs[0].ime_composing = true;
    assert(!koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"en-US"));
    ws.tabs[0].ime_composing = false;
    assert(!ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0);
    assert(koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"pt-BR"));
    assert(koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"pt-BR"));
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1 && ws.tabs[0].save_count == 0);
    assert(ws.tabs[0].anchor_byte == 7 && ws.tabs[0].caret_byte == 3);
    assert(koffice_workspace::open_proofing(ws));
    assert(ws.tabs[0].proofing.text[..] == "pt-BR" && ws.tabs[0].proofing.index == -1);
    assert(!koffice_workspace::set_proofing_language(ws,doc,sheet,calc,deck,md,pdf_doc,"en-GB"));
    let enter = """[{"action":"input","type":"key","key":"Enter"},{"action":"input","type":"key","key":"Enter"}]""";
    assert(koffice_workspace::exec_script_json(ws,enter,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].overlay.active_dialog == ui_dialogs::DIALOG_NONE && ws.tabs[0].undo_depth == 1);
    var persisted: u8[>..] = [];
    assert(read_file(path[..],persisted) && persisted[..] == original[..]);
}

fn test_proofing_reaches_all_choices_in_a_small_window() {
    let box = word_proofing::layout(320,320);
    assert(box.y >= 0 && box.buttons+46 <= 320 && box.x >= 0 && box.x+box.width <= 320);
    var d = word_proofing::Draft { .. };
    var key = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, .. };
    key.key.append("ArrowDown");
    for i in word_proofing::TAGS.len {
        assert(word_proofing::event(d,box,key) == 0);
        assert(d.offset <= d.index && d.index < d.offset+box.rows);
    }
    let click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 80, y: box.y+100+(box.rows-1)*24, .. };
    assert(word_proofing::event(d,box,click) == 0 && d.text[..] == "x-none" && d.focus == 0 && !d.expanded);
    key.key.clear();
    key.key.append("Tab");
    assert(word_proofing::event(d,box,key) == 0 && d.focus == 1);
    key.mods = kgpui_input::MOD_SHIFT;
    assert(word_proofing::event(d,box,key) == 0 && d.focus == 0);
}

fn test_proofing_style_is_explicit_and_reversible() {
    let box = word_proofing::layout(320,720);
    var d = word_proofing::Draft { mixed:true, .. };
    let hit = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN, x:250, y:box.y+48, .. };
    assert(word_proofing::event(d,box,hit) == 0 && d.inherit_style && !d.mixed && !d.expanded);
    var key = kgpui_input::UiEvent { kind:kgpui_input::EVT_KEY_DOWN, .. };
    key.key.append("Tab");
    for i in 4 {
        assert(word_proofing::event(d,box,key) == 0 && d.focus == (i+1)%4);
    }
    key.key.clear();
    key.key.append("Enter");
    assert(word_proofing::event(d,box,key) == word_proofing::APPLY);
    var input = kgpui_input::UiEvent { kind:kgpui_input::EVT_TEXT_INPUT, .. };
    input.text.append("pt-BR");
    assert(word_proofing::event(d,box,input) == 0 && !d.inherit_style && d.text[..] == "pt-BR");
    d.focus = word_proofing::STYLE_FOCUS;
    assert(word_proofing::event(d,box,key) == 0 && d.inherit_style && d.text.len == 0);
    key.key.clear();
    key.key.append("Backspace");
    assert(word_proofing::event(d,box,key) == 0 && !d.inherit_style);
}

fn test_inherit_latin_preserves_other_languages_and_skips_unset_runs() {
    var book = opc::Book { .. };
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let source = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body><w:p>",
        "<w:r><w:rPr><w:lang w:val=\"en-US\" w:eastAsia=\"zh-CN\" w:bidi=\"ar-SA\"/></w:rPr><w:t>ABC</w:t></w:r>",
        "<w:r><w:t>DEF</w:t></w:r></w:p></w:body></w:document>");
    assert(opc::set_part(book,"word/document.xml",source[..]));
    var state = docx_format::LanguageSelection { .. };
    assert(docx_format::edit_selection(book,1,1,4,0,false,"",state) == 0 && state.mixed);
    assert(opc::read(book,"word/document.xml") == source[..]);
    assert(docx_format::edit_selection(book,1,1,4,0,false,"",state,true) == 1);
    let changed = opc::read(book,"word/document.xml");
    assert(find(changed,"w:val=\"en-US\"") >= 0 && find(changed,"<w:t>A</w:t>") >= 0);
    assert(find(changed,"<w:lang w:eastAsia=\"zh-CN\" w:bidi=\"ar-SA\"/></w:rPr><w:t>BC</w:t>") >= 0);
    assert(find(changed,"<w:r><w:t>DEF</w:t></w:r>") >= 0);
    var after = docx_format::LanguageSelection { .. };
    assert(docx_format::edit_selection(book,1,1,4,0,false,"",after,true) == 0 && !after.mixed && after.value.len == 0);
}

fn test_localized_close_button_dismisses_both_layers() {
    for w in [320,375,420,1280] {
        let box = word_proofing::layout(w,720);
        let right = box.x+box.width;
        for x in [right-68,right-40,right-13] {
            for y in [box.y+4,box.y+18,box.y+32] {
                var d = word_proofing::Draft { .. };
                let ev = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN,x:x,y:y,.. };
                assert(word_proofing::event(d,box,ev) == word_proofing::CANCEL);
            }
        }
        var d = word_proofing::Draft { .. };
        var ev = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN,x:right-40,y:box.y+33,.. };
        assert(word_proofing::event(d,box,ev) == 0 && d.expanded);
        ev.x = right-69;
        ev.y = box.y+12;
        assert(word_proofing::event(d,box,ev) == 0 && d.expanded);
        ev.x = right-40;
        d.composing = true;
        assert(word_proofing::event(d,box,ev) == 0 && d.composing);
    }
}
