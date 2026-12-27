import std;
import os;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn test_pdf_toolbar_saves_the_edited_tab_and_keeps_a_failed_edit_for_retry() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-pdf-",folder));
    defer os::remove_dir_all(folder[..]);
    let first = str(folder[..],"/first.pdf");
    let second = str(folder[..],"/第二 份.pdf");
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    assert(write_file_atomic(first[..],raw[..]) && write_file_atomic(second[..],raw[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:375,height:812,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var p = pdf::PdfDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,first[..],doc,sheet,calc,deck,md,p,cm) == 0);
    let save = """[{"action":"input","type":"click","x":91,"y":15}]""";
    assert(koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,p,cm));
    assert(ws.tabs[0].save_count == 1);
    assert(koffice_workspace::open_tab_from_disk(ws,second[..],doc,sheet,calc,deck,md,p,cm) == 1);
    let rotate = """[{"action":"rotate_pdf_pages","pageIndexes":[0],"degrees":90}]""";
    assert(koffice_workspace::exec_script_json(ws,rotate,doc,sheet,calc,deck,md,p,cm));
    assert(write_file_atomic(second[..],"external edit"));
    assert(!koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,p,cm));
    assert(ws.active_tab == 1 && ws.tabs[1].pdf_save_failed && ws.tabs[1].dirty);
    assert(ws.tabs[1].undo_depth == 1 && ws.tabs[1].save_count == 0 && p.pages[0].rotation_deg == 90);
    var actual: u8[>..] = [];
    assert(read_file(second[..],actual) && actual[..] == "external edit");
    assert(write_file_atomic(second[..],raw[..]));
    assert(koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,p,cm));
    assert(ws.active_tab == 1 && !ws.tabs[1].pdf_save_failed && !ws.tabs[1].dirty && ws.tabs[1].save_count == 1);
    actual.clear();
    var loaded = pdf::PdfDocument { .. };
    assert(read_file(second[..],actual) && pdf::open_bytes(actual[..],loaded) && loaded.pages[0].rotation_deg == 90);
    ws.width = 1280;
    let organize = """
    [{"action":"switch_tab","index":0},{"action":"input","type":"click","x":234,"y":15}]
    """;
    assert(koffice_workspace::exec_script_json(ws,organize,doc,sheet,calc,deck,md,p,cm));
    assert(ws.active_tab == 0 && ws.tabs[0].pdf_organizer);
    let back = """
    [{"action":"input","type":"key","key":"Escape"},{"action":"input","type":"click","x":290,"y":1}]
    """;
    assert(koffice_workspace::exec_script_json(ws,back,doc,sheet,calc,deck,md,p,cm));
    assert(ws.active_tab == 1 && p.pages[0].rotation_deg == 90);
    actual.clear();
    assert(read_file(first[..],actual) && actual[..] == raw[..] && ws.tabs[0].save_count == 1);
}
