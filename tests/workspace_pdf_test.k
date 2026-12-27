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

fn test_pdf_workspace_edit_search_and_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-pdf-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/批注 test.pdf");
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"Workspace","Test");
    for i in 3 {
        if i > 0 { writer::add_page_break(doc); }
        writer::add_paragraph(doc,"Alpha 文本",28);
    }
    var bytes: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc,bytes));
    assert(write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 900, .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var p = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 0);
    var hits: pdf::PdfSearchHit[>..] = [];
    assert(pdf::search_window(p,"Alpha",hits,1,1) == 3 && hits.len == 1 && hits[0].page_index == 1);
    assert(pdf::search_window(p,"Alpha",hits,0,5,2) == 1 && hits.len == 1 && hits[0].page_index == 2);
    assert(pdf::search_window(p,"Alpha",hits,0,5,3) == 0 && hits.len == 0);
    let search = """
    [{"action":"shortcut","key":"f"},{"action":"input","type":"ime_commit","text":"Alpha"},
     {"action":"input","type":"key","key":"Enter"},{"action":"input","type":"click","x":847,"y":15}]
    """;
    assert(koffice_workspace::exec_script_json(ws,search,doc,sheet,calc,deck,md,p,cm));
    assert(ws.tabs[0].pdf_search.current == 2 && ws.tabs[0].pdf_search.count == 3 && p.active_page == 1);
    let prev = """[{"action":"input","type":"click","x":825,"y":15}]""";
    assert(koffice_workspace::exec_script_json(ws,prev,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 0 && ws.tabs[0].pdf_search.current == 1);
    assert(koffice_workspace::exec_script_json(ws,prev,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 2 && ws.tabs[0].pdf_search.current == 3);
    let clear = """[{"action":"input","type":"click","x":800,"y":15},{"action":"input","type":"click","x":847,"y":15}]""";
    assert(koffice_workspace::exec_script_json(ws,clear,doc,sheet,calc,deck,md,p,cm));
    assert(ws.tabs[0].pdf_search.focused && ws.tabs[0].pdf_search.query.len == 0 && ws.tabs[0].pdf_search.count == 0);
    assert(p.active_page == 2 && !p.dirty && !ws.tabs[0].dirty && ws.tabs[0].save_count == 0);
    var saved: u8[>..] = [];
    assert(read_file(path[..],saved) && saved[..] == bytes[..]);
    let edit = """
    [{"action":"input","type":"click","x":431,"y":18},
     {"action":"input","type":"click","x":650,"y":320},
     {"action":"ime_commit","text":"Reviewed"},{"action":"shortcut","key":"s"},
     {"action":"ime_commit","text":" again"},{"action":"shortcut","key":"s"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,edit,doc,sheet,calc,deck,md,p,cm));
    assert(p.annotations.len == 1 && p.annotations[0].text[..] == "Reviewed again" && p.annotations[0].page_index == 2);
    assert(ws.tabs[0].save_count == 2 && ws.tabs[0].undo_depth == 3);
    let undo = """[{"action":"shortcut","key":"z"}]""";
    let redo = """[{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws,undo,doc,sheet,calc,deck,md,p,cm));
    assert(p.annotations.len == 1 && p.annotations[0].text[..] == "Reviewed" && ws.tabs[0].dirty);
    assert(koffice_workspace::exec_script_json(ws,undo,doc,sheet,calc,deck,md,p,cm));
    assert(p.annotations.len == 1 && p.annotations[0].text[..] == "Insert text");
    assert(koffice_workspace::exec_script_json(ws,redo,doc,sheet,calc,deck,md,p,cm));
    assert(p.annotations.len == 1 && p.annotations[0].text[..] == "Reviewed");
    assert(koffice_workspace::exec_script_json(ws,redo,doc,sheet,calc,deck,md,p,cm));
    assert(p.annotations[0].text[..] == "Reviewed again" && !ws.tabs[0].dirty);
    let more = """
    [{"action":"ime_commit","text":"👩🏽‍💻"},{"action":"input","type":"key","key":"Backspace"},
     {"action":"input","type":"click","x":941,"y":15},{"action":"ime_commit","text":"Other"},{"action":"save"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,more,doc,sheet,calc,deck,md,p,cm));
    assert(p.annotations.len == 2 && p.annotations[0].text[..] == "Reviewed again");
    assert(p.annotations[1].page_index == 1 && p.annotations[1].text[..] == "Other");
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 1);
    assert(p.annotations.len == 2 && p.annotations[1].text[..] == "Reviewed again");
    let id = p.annotations[1].object_id;
    let resume = """
    [{"action":"input","type":"click","x":1040,"y":15},{"action":"input","type":"click","x":1040,"y":15},
     {"action":"input","type":"click","x":660,"y":330},{"action":"ime_commit","text":"!"},{"action":"save"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,resume,doc,sheet,calc,deck,md,p,cm));
    saved.clear();
    assert(read_file(path[..],saved) && starts_with(saved[..],bytes[..]) && pdf::open_bytes(saved[..],p));
    assert(p.annotations.len == 2 && p.annotations[1].object_id == id && p.annotations[1].text[..] == "Reviewed again!");
    assert(p.annotations[0].text[..] == "Other" && !pdf::set_free_text(p,2,p.annotations[0].id,"wrong page"));
}

fn test_pdf_organizer_history_and_page_bindings() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-organizer-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/pages.pdf");
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"Organization","Test");
    for i in 3 {
        if i > 0 { writer::add_page_break(doc); }
        writer::add_paragraph(doc,str("Page ",i+1),28);
    }
    var bytes: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc,bytes));
    var p = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],p));
    for i in 3 {
        if i > 0 { assert(pdf::rotate_page(p,i,i*90)); }
        assert(pdf::add_annotation(p,i,pdf::TOOL_FREETEXT,0.2,0.3,0.3,0.1,0x112233,str("Note ",i+1)) > 0);
    }
    assert(pdf::export_organized_pdf(p,bytes) && write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 900, .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 0);
    let rotate = """
    [{"action":"input","type":"click","x":235,"y":15},{"action":"input","type":"click","x":630,"y":180}]
    """;
    assert(koffice_workspace::exec_script_json(ws,rotate,doc,sheet,calc,deck,md,p,cm));
    assert(p.pages[0].rotation_deg == 90 && ws.tabs[0].dirty && !ws.tabs[0].pdf_organizer);
    // Simulate another process changing the document while the first page is rotated.
    assert(write_file_atomic(path[..],"concurrent edit"));
    let save = """[{"action":"save"}]""";
    assert(!koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,p,cm));
    assert(ws.tabs[0].pdf_save_failed && ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1);
    var conflict: u8[>..] = [];
    assert(read_file(path[..],conflict) && conflict[..] == "concurrent edit");
    assert(write_file_atomic(path[..],bytes[..]));
    assert(koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,p,cm));
    assert(!ws.tabs[0].pdf_save_failed && !ws.tabs[0].dirty && ws.tabs[0].save_count == 1);
    conflict.clear();
    var rotated = pdf::PdfDocument { .. };
    assert(read_file(path[..],conflict) && pdf::open_bytes(conflict[..],rotated));
    assert(rotated.pages[0].rotation_deg == 90 && rotated.annotations[0].text[..] == "Note 1");
    assert(koffice_workspace::exec_script_json(ws,"""[{"action":"shortcut","key":"z"},{"action":"save"}]""",
        doc,sheet,calc,deck,md,p,cm));
    conflict.clear();
    assert(read_file(path[..],conflict) && conflict[..] == bytes[..]);
    let move = """
    [{"action":"input","type":"click","x":234,"y":15},{"action":"input","type":"click","x":644,"y":141},
     {"action":"save"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,move,doc,sheet,calc,deck,md,p,cm));
    assert(!ws.tabs[0].pdf_organizer && p.active_page == 1 && p.pages[0].rotation_deg == 90);
    assert(p.annotations[0].page_index == 1 && p.annotations[1].page_index == 0);
    let undo = """[{"action":"shortcut","key":"z"}]""";
    let redo = """[{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws,undo,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 0 && p.pages[0].rotation_deg == 0 && p.annotations[0].page_index == 0);
    assert(koffice_workspace::exec_script_json(ws,redo,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 1 && p.pages[0].rotation_deg == 90 && !ws.tabs[0].dirty);
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 1);
    assert(p.annotations[0].text[..] == "Note 2" && p.pages[1].rotation_deg == 0);
    let request = """
    [{"action":"input","type":"click","x":235,"y":15},{"action":"input","type":"click","x":740,"y":141}]
    """;
    assert(koffice_workspace::exec_script_json(ws,request,doc,sheet,calc,deck,md,p,cm));
    assert(ws.tabs[1].pdf_confirm && !ws.tabs[1].dirty && p.pages.len == 3);
    let cancel = """[{"action":"input","type":"key","key":"Escape"}]""";
    assert(koffice_workspace::exec_script_json(ws,cancel,doc,sheet,calc,deck,md,p,cm));
    assert(!ws.tabs[1].pdf_confirm && !ws.tabs[1].pdf_organizer && p.pages.len == 3);
    let confirm = """[{"action":"input","type":"key","key":"Enter"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws,request,doc,sheet,calc,deck,md,p,cm));
    assert(koffice_workspace::exec_script_json(ws,confirm,doc,sheet,calc,deck,md,p,cm));
    assert(p.pages.len == 2 && p.pages[0].rotation_deg == 0 && p.pages[1].rotation_deg == 180);
    assert(pdf::active_annotation_count(p) == 2 && p.annotations[1].page_index == 0);
    assert(koffice_workspace::exec_script_json(ws,undo,doc,sheet,calc,deck,md,p,cm));
    assert(p.pages.len == 3 && p.pages[0].rotation_deg == 90 && pdf::active_annotation_count(p) == 3);
    assert(koffice_workspace::exec_script_json(ws,redo,doc,sheet,calc,deck,md,p,cm));
    assert(p.pages.len == 2 && !ws.tabs[1].dirty);
    assert(koffice_workspace::exec_script_json(ws,request,doc,sheet,calc,deck,md,p,cm));
    assert(koffice_workspace::exec_script_json(ws,confirm,doc,sheet,calc,deck,md,p,cm));
    assert(p.pages.len == 1 && p.pages[0].rotation_deg == 180);
    assert(koffice_workspace::exec_script_json(ws,request,doc,sheet,calc,deck,md,p,cm));
    assert(!ws.tabs[1].pdf_confirm && p.pages.len == 1 && !ws.tabs[1].dirty);
    var saved: u8[>..] = [];
    assert(read_file(path[..],saved) && pdf::open_bytes(saved[..],p));
    assert(p.pages.len == 1 && p.annotations.len == 1 && p.annotations[0].text[..] == "Note 3");
}

fn test_pdf_organizer_and_scripts_protect_bookmark_destinations() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-pdf-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/书签.pdf");
    var raw: u8[>..] = [];
    raw.append("%PDF-1.7\n");
    var offsets: i64[>..] = [];
    offsets.push(0);
    for body,i in [
        "/Type /Catalog /Pages 2 0 R /Outlines 5 0 R",
        "/Type /Pages /Count 2 /Kids [3 0 R 4 0 R]",
        "/Type /Page /Parent 2 0 R /Resources << >> /MediaBox [0 0 400 500]",
        "/Type /Page /Parent 2 0 R /Resources << >> /MediaBox [0 0 500 500]",
        "/Type /Outlines /First 6 0 R /Last 6 0 R /Count 1",
        "/Title (Bookmark) /Parent 5 0 R /Dest [3 0 R /Fit]"
    ] {
        offsets.push(raw.len);
        format(raw,i+1," 0 obj\n<< ",body," >>\nendobj\n");
    }
    assert(pdf::write_index(raw,offsets[..],"<< /Root 1 0 R /Size 7 >>"));
    assert(write_file_atomic(path[..],raw[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:900,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var p = pdf::PdfDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 0);
    let clicks = """
    [{"action":"input","type":"click","x":235,"y":15},
     {"action":"input","type":"click","x":740,"y":141},
     {"action":"input","type":"click","x":644,"y":141}]
    """;
    assert(koffice_workspace::exec_script_json(ws,clicks,doc,sheet,calc,deck,md,p,cm));
    assert(ws.tabs[0].pdf_organizer && !ws.tabs[0].pdf_confirm && !ws.tabs[0].dirty);
    let next = """
    [{"action":"input","type":"click","x":745,"y":98},
     {"action":"input","type":"click","x":547,"y":141},{"action":"save"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,next,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 1 && p.pages[0].object_id == 3 && ws.tabs[0].undo_depth == 0);
    let remove = """[{"action":"delete_pdf_pages","pageIndexes":[0]}]""";
    let move = """[{"action":"reorder_pdf_pages","pageOrder":[1,0]}]""";
    assert(!koffice_workspace::exec_script_json(ws,remove,doc,sheet,calc,deck,md,p,cm));
    assert(ws.last_error[..] == "unsupported_pdf_page_edit");
    assert(!koffice_workspace::exec_script_json(ws,move,doc,sheet,calc,deck,md,p,cm));
    assert(ws.last_error[..] == "unsupported_pdf_page_edit");
    var unchanged: u8[>..] = [];
    assert(!p.dirty && p.pages.len == 2 && read_file(path[..],unchanged) && unchanged[..] == raw[..]);
}
