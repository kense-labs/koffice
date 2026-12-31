// Project the Aster prompt lifecycle onto the KOffice link dialog.
import std;
import os;
import kgpui;
import koffice_i18n;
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
    let argv = args();
    let english = argv.len == 2 && argv[1] == "en-US";
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("prompt-escape-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/input.md");
    assert(write_file_atomic(path[..],"Alpha"));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:800,.. };
    if english { ws.locale = i18n::LOCALE_EN_US; }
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
    if english {
        let pal = kgpui_theme::palette(ws.theme_mode,ws.tabs[0].surface);
        var reference = raster::Canvas { .. };
        assert(kgpui_window::attach_fonts(reference,fonts));
        assert(raster::init(reference,416,218,pal.panel));
        raster::button_text(reference,244,170,76,34,"Cancel",14,pal.body);
        raster::fill_rounded_rect(reference,326,170,72,34,6,pal.panel_strong);
        raster::button_text(reference,326,170,72,34,"OK",14,pal.ink);
        var ok = 0;
        var cancel_ink = 0;
        for y in 34 {
            for i in 158 {
                let x = i+240;
                let want = raster::get_pixel(reference,x,y+170);
                let got = raster::get_pixel(frame,432+x,291+170+y);
                assert(want.r == got.r && want.g == got.g && want.b == got.b && want.a == got.a);
                if x < 320 && got.r != pal.panel.r { cancel_ink++; }
                if x >= 348 && x < 385 && got.r != pal.panel_strong.r { ok++; }
            }
        }
        assert(ok > 20 && cancel_ink > 50);
    }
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
    // Only the focus outline around the link button can have changed.
    let palette = kgpui_theme::palette(ws.theme_mode,ws.tabs[0].surface);
    assert(ws.tabs[0].md_invoker == 12);
    for y in 800 {
        if y >= 4 && y < 34 {
            let row = y*frame.stride+1;
            assert(initial[row..row+611*4] == frame.pixels[row..row+611*4]);
            assert(initial[row+641*4..row+1280*4] == frame.pixels[row+641*4..row+1280*4]);
            let edge = raster::get_pixel(frame,611,y);
            assert(edge.r == palette.blue.r && edge.g == palette.blue.g && edge.b == palette.blue.b);
        } else {
            let row = y*frame.stride;
            assert(initial[row..row+frame.stride] == frame.pixels[row..row+frame.stride]);
        }
    }
    let enter = """[{"action":"input","type":"key","key":"Enter","mods":0}]""";
    assert(koffice_workspace::exec_script_json(ws,enter,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].md_prompt.kind[..] == "link" && ws.tabs[0].md_prompt.url.draft.len == 0);
    if english {
        let stop = """[{"action":"input","type":"click","x":717,"y":477}]""";
        assert(koffice_workspace::exec_script_json(ws,stop,doc,sheet,calc,deck,md,pdf_doc,cm));
        assert(ws.tabs[0].md_prompt.kind.len == 0 && ws.tabs[0].md_invoker == 12);
        let apply = """[{"action":"input","type":"key","key":"Enter","mods":0},{"action":"input","type":"text","text":"https://example.org"},{"action":"input","type":"click","x":793,"y":477}]""";
        assert(koffice_workspace::exec_script_json(ws,apply,doc,sheet,calc,deck,md,pdf_doc,cm));
        assert(ws.tabs[0].md_prompt.kind.len == 0 && ws.tabs[0].undo_depth == 1);
        assert(find(ws.md_source[..],"](https://example.org)") >= 0);
    }
    var saved: u8[>..] = [];
    assert(read_file(path[..],saved) && saved[..] == "Alpha");
    print(if english { "OK|Cancel|returned" } else { "url|closed|13|returned" });
}
