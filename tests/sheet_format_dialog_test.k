import std;
import os;
import koffice_opc;
import koffice_raster;
import kgpui;
import kgpui.native_host;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn exercise_format(reduced: bool) {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("sheet-format-",folder));
    defer os::remove_dir_all(folder[..]);
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes));
    let path = str(folder[..],"/sheet.xlsx");
    assert(write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:1280, height:468, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var c = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(c,fonts));
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
    var t = dialog_motion::Transition { .. };
    var presented: u8[>..] = [];
    var exact: u8[>..] = [];
    assert(koffice_workspace::render_active_frame(ws,c,doc,sheet,calc,deck,md,pdoc,cm));
    assert(dialog_motion::update(t,0,0,reduced,0,c,presented));
    let times: i64[2] = [160,200];
    for duration,i in times {
        var before: u8[>..] = [];
        before.append(presented[..]);
        let click = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN,
            x:if i == 0 { 970 } else { 790 }, y:if i == 0 { 96 } else { 163 }, .. };
        assert(koffice_workspace::dispatch_canvas_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm,c));
        let id = koffice_workspace::modal_id(ws);
        assert(id == (if i == 0 { 5 } else { 0 }));
        assert(koffice_workspace::render_active_frame(ws,c,doc,sheet,calc,deck,md,pdoc,cm));
        assert(kgpui_native::canvas_to_tight_rgba(c,exact));
        assert(before[..] != exact[..]);
        let now = 500*i+10;
        assert(dialog_motion::update(t,0,id,reduced,now,c,presented));
        if reduced {
            assert(t.duration_ms == 0 && t.source.len == 0 && presented[..] == exact[..]);
        } else {
            assert(t.duration_ms == duration && presented[..] == before[..]);
            assert(dialog_motion::update(t,0,id,false,now+duration/2,c,presented));
            assert(presented[..] != before[..] && presented[..] != exact[..]);
            assert(dialog_motion::update(t,0,id,false,now+duration-1,c,presented));
            assert(t.duration_ms == duration && presented[..] != exact[..]);
            assert(dialog_motion::update(t,0,id,false,now+duration,c,presented));
            assert(t.duration_ms == 0 && presented[..] == exact[..]);
        }
    }
    assert(ws.tabs[0].format_focus && !ws.tabs[0].dirty);
    var key = kgpui_input::UiEvent { kind:kgpui_input::EVT_KEY_DOWN, .. };
    key.key.append("Enter");
    assert(koffice_workspace::dispatch_canvas_event(ws,key,doc,sheet,calc,deck,md,pdoc,cm,c));
    assert(koffice_workspace::modal_id(ws) == 5 && !ws.tabs[0].cell_input.active);
}

fn test_format_dialog_motion_lifetime() { exercise_format(false); }
fn test_format_dialog_reduced_motion_lifetime() { exercise_format(true); }
