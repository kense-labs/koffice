import std;
import os;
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

fn test_worksheet_ribbon_scroll_bounds_and_clipping() {
    let widths: i64[4] = [321,507,908,1213];
    for w in widths {
        for i in 2 {
            let d = i + 1;
            var c = raster::Canvas { dpr: d, .. };
            let p = kgpui_theme::palette(i,kgpui_theme::SURFACE_SPREADSHEET);
            assert(raster::init(c,w,120,p.panel));
            let g = koffice_surface::sheet_ribbon_layout(c,w,i == 1,0);
            assert(!g.backward && g.forward && g.viewport == w-62);
            koffice_surface::draw_sheet_ribbon(c,w,p,i == 1,0);
            assert(raster::count_non_bg_pixels(c,4*d,41*d,27*d,63*d,p.panel) > 100);
            assert(raster::count_non_bg_pixels(c,(w-31)*d,41*d,27*d,63*d,p.panel) > 100);
            assert(raster::count_non_bg_pixels(c,0,0,w*d,36*d,p.panel) == 0);
            assert(raster::count_non_bg_pixels(c,0,110*d,w*d,10*d,p.panel) == 0);
            assert(koffice_surface::sheet_ribbon_click(g,15,56) == 0);
            assert(koffice_surface::sheet_ribbon_click(g,w-31,40) == 0);
            assert(koffice_surface::sheet_ribbon_click(g,w-31,41) > 0);
            assert(koffice_surface::sheet_ribbon_click(g,w-5,103) > 0);
            assert(koffice_surface::sheet_ribbon_click(g,w-5,104) == 0);
            assert(koffice_surface::sheet_ribbon_click(g,w-32,78) == 0);
            assert(koffice_surface::sheet_ribbon_click(g,w-4,78) == 0);
            var current = g;
            for attempt in 20 {
                if !current.forward { break; }
                let next = koffice_surface::sheet_ribbon_click(current,w-23,68);
                assert(next > current.offset && next - current.offset < current.viewport);
                current = koffice_surface::sheet_ribbon_layout(c,w,i == 1,next);
            }
            assert(current.backward && !current.forward);
            assert(current.offset + current.viewport >= current.edges[4] - 2);
            assert(koffice_surface::sheet_ribbon_click(current,w-23,68) == current.offset);
            assert(koffice_surface::sheet_ribbon_click(current,3,68) == current.offset);
            assert(koffice_surface::sheet_ribbon_click(current,31,68) == current.offset);
            assert(koffice_surface::sheet_ribbon_click(current,30,68) < current.offset);
            let wide = koffice_surface::sheet_ribbon_layout(c,1920,i == 1,current.offset);
            assert(!wide.backward && !wide.forward && wide.offset == 0 && wide.viewport == 1920);
            for attempt in 20 {
                if !current.backward { break; }
                let next = koffice_surface::sheet_ribbon_click(current,4,41);
                assert(next < current.offset && current.offset - next < current.viewport);
                current = koffice_surface::sheet_ribbon_layout(c,w,i == 1,next);
            }
            assert(current.offset == 0 && current.forward);
        }
    }
}

fn test_worksheet_ribbon_scroll_only_changes_active_view() {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes));
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-sheet-ribbon-",folder));
    let path = str(folder[..],"/试算表 1.xlsx");
    assert(write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 571, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
    assert(koffice_workspace::select_cell(ws,sheet,5,3));
    var click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 551, y: 67, .. };
    assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    let scroll = ws.tabs[0].ribbon.scroll_left;
    assert(scroll > 0);
    click.y = 17;
    assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    assert(ws.tabs[0].ribbon.collapsed);
    click.x = 19;
    click.y = 67;
    koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm);
    assert(ws.tabs[0].ribbon.scroll_left == scroll);
    click.x = 551;
    click.y = 17;
    assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    click.x = 19;
    click.y = 67;
    assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    assert(ws.tabs[0].ribbon.scroll_left == 0 && !ws.tabs[0].dirty);
    assert(ws.tabs[0].active_row == 5 && ws.tabs[0].active_col == 3);
    assert(os::remove_dir_all(folder[..]));
}
