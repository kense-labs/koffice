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

fn test_workspace_slide_notes_focus_history_and_reload() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-notes-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/演讲.pptx");
    var bytes: u8[>..] = [];
    assert(read_file("tests/fixtures/pptx/ent_deck_01.pptx",bytes));
    assert(write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 800, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    let count = deck.elements.len;
    let nspec = koffice_surface::PresentationSurfaceSpec { width:ws.width, height:koffice_workspace::editor_height(ws), .. };
    let ng = koffice_surface::slide_geometry(nspec,deck);
    let click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN,
        x:ng.notes_left+ng.notes_width/2, y:ng.notes_top+ng.notes_height/2, .. };
    assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].notes_focused);
    var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_COMMIT, .. };
    ev.text.append("备注 <&>👩🏽‍💻");
    assert(koffice_workspace::dispatch_ui_event(ws,ev,doc,sheet,calc,deck,md,pdf_doc,cm));
    var back = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, .. };
    back.key.append("Backspace");
    assert(koffice_workspace::dispatch_ui_event(ws,back,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(deck.slides[0].notes[..] == "备注 <&>" && deck.elements.len == count);
    assert(koffice_workspace::exec_script_json(ws,"""[{"action":"shortcut","key":"z","mods":1}]""",
        doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(deck.slides[0].notes[..] == "备注 <&>👩🏽‍💻");
    let edits = """
    [{"action":"shortcut","key":"z","mods":3},{"action":"add_slide","text":"第二页"},
     {"action":"set_notes","index":1,"text":"第一行\n第二行"},{"action":"save"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,edits,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 1);
    assert(deck.slides.len == 2 && deck.slides[0].notes[..] == "备注 <&>");
    assert(deck.slides[1].notes[..] == "第一行\n第二行" && deck.elements.len == count+1);
    var long: u8[>..] = [];
    for _ in 171 { long.append("测"); }
    assert(!pptx::set_slide_notes(deck,0,long[..]));
    assert(deck.slides[0].notes[..] == "备注 <&>" && !deck.dirty);
}

fn test_presenter_autoplay_tracks_slide_clock_without_mutating_history() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-notes-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/演讲.pptx");
    var bytes: u8[>..] = [];
    assert(read_file("tests/fixtures/pptx/ent_deck_01.pptx",bytes));
    assert(write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 800, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);

    let commands = """
    [{"action":"add_slide","text":"末页"},{"action":"set_transition","index":0,"effect":"fade","advanceMs":5000},
     {"action":"set_transition","index":1,"effect":"push","advanceMs":1000},{"action":"select_slide","index":0},
     {"action":"save"},{"action":"set_slide_view","mode":"presenter"}]
    """;
    assert(koffice_workspace::exec_script_json(ws,commands,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(deck.view_mode == pptx::VIEW_PRESENTER && deck.slides.len == 2);
    let cursor = ws.tabs[0].cursor;
    ws.reduce_motion = false;
    assert(koffice_workspace::playback_tick(ws,deck,1000));
    assert(deck.play_progress == 0);
    assert(koffice_workspace::playback_tick(ws,deck,1200));
    assert(deck.play_progress == 50);
    assert(koffice_workspace::playback_tick(ws,deck,5999));
    assert(deck.active_slide == 0 && deck.play_progress == 100);
    ws.reduce_motion = true;
    assert(koffice_workspace::playback_tick(ws,deck,6000));
    assert(deck.active_slide == 1 && deck.play_progress == 100);
    assert(!koffice_workspace::playback_tick(ws,deck,6999));
    assert(koffice_workspace::playback_tick(ws,deck,7000));
    assert(deck.view_mode == pptx::VIEW_NORMAL && ws.tabs[0].cursor == cursor);
}
