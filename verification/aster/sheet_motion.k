// Sample the same K presentation buffer that feeds the native host. The
// preference is injected. This probe cannot establish the OS setting.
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

fn main() {
    let argv = args();
    assert(argv.len == 2 && (argv[1] == "normal" || argv[1] == "reduce"));
    let reduce = argv[1] == "reduce";
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("dialog-lifetime-",folder));
    defer os::remove_dir_all(folder[..]);
    var file: u8[>..] = [];
    let path = str(folder[..],"/book.xlsx");
    assert(markup::create_blank_xlsx(file) && write_file_atomic(path[..],file[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:468,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var c = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(c,fonts));
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    var t = dialog_motion::Transition { .. };
    var pixels: u8[>..] = [];
    var initial: u8[>..] = [];
    var delays: i64[2] = [0;2];
    var visible = false;
    var removed = false;
    var animated = 0;
    for i in 3 {
        if i != 0 {
            let action = if i == 1 { """[{"action":"input","type":"click","x":970,"y":96}]""" }
                else { """[{"action":"input","type":"click","x":790,"y":163}]""" };
            assert(koffice_workspace::exec_script_json(ws,action,doc,sheet,calc,deck,md,pdf_doc,cm));
        }
        assert(koffice_workspace::render_active_frame(ws,c,doc,sheet,calc,deck,md,pdf_doc,cm));
        let target = koffice_workspace::modal_id(ws);
        let start = clock_ns()/1000000;
        assert(dialog_motion::update(t,0,target,reduce,start,c,pixels));
        if i == 0 { initial.append(pixels[..]); continue; }
        delays[i-1] = t.duration_ms;
        while t.duration_ms > 0 {
            animated++;
            assert(animated < 128);
            sleep_ms(8);
            assert(dialog_motion::update(t,0,target,reduce,clock_ns()/1000000,c,pixels));
        }
        // Compare every pixel of the dialog footprint, excluding the button
        // in the toolbar where focus returns after dismissal.
        var changed = 0;
        for row in 184 {
            let first = ((142+row)*1280+442)*4;
            if initial[first..first+396*4] != pixels[first..first+396*4] { changed++; }
        }
        if i == 1 { visible = target == 5 && changed > 160; }
        else { removed = target == 0 && changed == 0; }
    }
    let focus = ws.tabs[0].format_focus;
    let activate = """[{"action":"input","type":"key","key":"Enter","mods":0}]""";
    assert(koffice_workspace::exec_script_json(ws,activate,doc,sheet,calc,deck,md,pdf_doc,cm));
    let returned = focus && koffice_workspace::modal_id(ws) == 5 && !ws.tabs[0].cell_input.active;
    assert(!ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0 && ws.tabs[0].save_count == 0);
    print(str(delays[0],"|",delays[1],"|",animated,"|",if visible { 1 } else { 0 },
        "|",if removed { 1 } else { 0 },"|",if returned { 1 } else { 0 }));
}
