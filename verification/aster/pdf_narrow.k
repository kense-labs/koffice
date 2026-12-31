// Exercise the production desktop event and rendering paths on a disposable
// copy of the pinned PDF. A disk conflict supplies the rejected write.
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

// Match the complete uncut label, including antialiased edge pixels, against
// a separately drawn reference. Only inspect the toolbar, never page content.
fn check_label(frame: const raster::Canvas&, fonts: const kgpui_window::FontBundle&, text: const u8[:],
               x: i64, y: i64, size: i64, ink: raster::Rgba, bg: raster::Rgba, button: bool = false) {
    assert(frame.width == 375 && frame.height == 812);
    var reference = raster::Canvas { .. };
    assert(kgpui_window::attach_fonts(reference,fonts));
    assert(raster::init(reference,375,76,bg));
    if button {
        raster::button_text(reference,x,y,67,30,text,size,ink);
    } else {
        raster::draw_text(reference,x,y,text,size,ink);
    }
    var pixels = 0;
    for row in 76 {
        for col in 375 {
            let expected = raster::get_pixel(reference,col,row);
            if expected.r == bg.r && expected.g == bg.g && expected.b == bg.b { continue; }
            assert(col > 0 && row > 0 && col < 374 && row < 75);
            let actual = raster::get_pixel(frame,col,row);
            assert(actual.r == expected.r && actual.g == expected.g && actual.b == expected.b && actual.a == expected.a);
            pixels++;
        }
    }
    assert(pixels > 25);
}

fn main() {
    let argv = args();
    assert(argv.len == 2);
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("pdf-feedback-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/input.pdf");
    var raw: u8[>..] = [];
    assert(read_file(argv[1],raw) && write_file_atomic(path[..],raw[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:375,height:812,locale:i18n::LOCALE_EN_US,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    let search = """[{"action":"input","type":"click","x":43,"y":52},{"action":"input","type":"ime_commit","text":"Alpha"},{"action":"shortcut","key":"Enter","mods":0}]""";
    assert(koffice_workspace::exec_script_json(ws,search,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].pdf_search.current == 1 && ws.tabs[0].pdf_search.count == 3);
    var fonts = kgpui_window::FontBundle { .. };
    var frame = raster::Canvas { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(frame,fonts));
    let p = kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_PDF);
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    check_label(frame,fonts,"1 / 3",132,47,12,p.body,p.panel_soft);
    assert(write_file_atomic(path[..],"external edit"));
    let save = """[{"action":"input","type":"click","x":91,"y":15}]""";
    assert(!koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].pdf_save_failed && ws.tabs[0].save_count == 0);
    var actual: u8[>..] = [];
    assert(read_file(path[..],actual) && actual[..] == "external edit");
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    let msg = "Save failed";
    let width = raster::measure_canvas_text(frame,msg,11);
    assert(width > 0 && width <= 67);
    check_label(frame,fonts,msg,67,5,11,p.red,p.panel,true);
    assert(write_file_atomic(path[..],raw[..]));
    assert(koffice_workspace::exec_script_json(ws,save,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(!ws.tabs[0].pdf_save_failed && ws.tabs[0].save_count == 1);
    print("1 / 3|Save failed|retry");
}
