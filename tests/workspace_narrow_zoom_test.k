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

// Exercise the same mouse path used by a native window at the three supported
// narrow Word widths. The compact controls must accept both directions.
fn test_word_narrow_status_zoom_accepts_real_clicks() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("word-narrow-zoom-",folder));
    defer os::remove_dir_all(folder[..]);
    var blank: u8[>..] = [];
    assert(markup::create_blank_docx(blank));
    for width in [320,375,420] {
        let path = str(folder[..],"/word-",width,".docx");
        assert(write_file_atomic(path[..],blank[..]));
        var ws = koffice_workspace::DesktopWorkspace { width: width, height: 720, .. };
        var doc = writer::WriterDocument { .. };
        var sheet = xlsx::SpreadsheetModel { .. };
        var calc = formula::Workbook { .. };
        var deck = pptx::PresentationDeck { .. };
        var md = markdown::MdDocument { .. };
        var pdoc = pdf::PdfDocument { .. };
        var cm = ui_context::ContextMenu { .. };
        assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
        let height = ws.height;
        let lo = koffice_surface::office_layout(width,height,false,kgpui_theme::SURFACE_DOCUMENT);
        let middle = lo.status_bar.y + lo.status_bar.h / 2;
        let minus,_,plus,_ = koffice_surface::zoom_geometry(width,true);
        assert(koffice_surface::zoom_hit(width,kgpui_theme::SURFACE_DOCUMENT,lo.status_bar.y,minus,middle) == 1);
        assert(koffice_surface::zoom_hit(width,kgpui_theme::SURFACE_DOCUMENT,lo.status_bar.y,plus,middle) == 2);
        var click = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN, x:minus, y:middle, .. };
        assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
        assert(ws.tabs[0].zoom_pct == 80);
        click.x = plus;
        assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
        assert(ws.tabs[0].zoom_pct == 90);
    }
}
