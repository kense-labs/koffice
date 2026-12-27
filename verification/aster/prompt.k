// Project the Aster prompt lifecycle onto the KOffice link dialog.
import std;
import os;
import kgpui;
import koffice_ui;
import koffice_i18n;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;
import koffice_raster;

fn main() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("prompt-escape-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/input.md");
    assert(write_file_atomic(path[..],"Alpha"));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:800,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    var fonts = kgpui_window::FontBundle { .. };
    var frame = raster::Canvas { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(frame,fonts));
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    var initial: u8[>..] = [];
    initial.append(frame.pixels[..]);
    let trigger = """[{"action":"input","type":"click","x":625,"y":18},{"action":"input","type":"ime_commit","text":"discard-me"}]""";
    assert(koffice_workspace::exec_script_json(ws,trigger,doc,sheet,calc,deck,md,pdf_doc,cm));
    let prompt = ws.tabs[0].md_prompt;
    assert(prompt.kind[..] == "link" && prompt.on_url && prompt.url.draft[..] == "discard-me");
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(frame.pixels[..] != initial[..]);
    let cancel = """[{"action":"input","type":"key","key":"Escape","mods":0}]""";
    assert(koffice_workspace::exec_script_json(ws,cancel,doc,sheet,calc,deck,md,pdf_doc,cm));
    let start = clock_ns();
    for i in 13 {
        if i > 0 { sleep_ms(25); }
        let hover = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_MOVE, x:619+i, y:18, .. };
        koffice_workspace::dispatch_ui_event(ws,hover,doc,sheet,calc,deck,md,pdf_doc,cm);
        assert(ws.tabs[0].md_prompt.kind.len == 0 && ws.tabs[0].md_prompt.url.draft.len == 0);
        assert(!ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0 && ws.tabs[0].save_count == 0);
        assert(ws.md_source[..] == "Alpha");
    }
    assert(clock_ns()-start >= 300000000);
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(initial[..] == frame.pixels[..]);
    var saved: u8[>..] = [];
    assert(read_file(path[..],saved) && saved[..] == "Alpha");
    print("url|closed|13");
}
