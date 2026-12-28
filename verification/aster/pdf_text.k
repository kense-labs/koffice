// Observe the live free text buffer and its rendered insertion point before
// the next save. Never infer focus or draft text from the exported file.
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
    let argv = args();
    assert(argv.len == 4);
    let path = str(argv[1]);
    var actions: u8[>..] = [];
    assert(read_file(argv[2],actions));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:900,theme_mode:kgpui_theme::THEME_LIGHT,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    assert(koffice_workspace::exec_script_json(ws,actions[..],doc,sheet,calc,deck,md,pdf_doc,cm));
    let t = ws.tabs[0];
    assert(t.dirty && !t.pdf_search.focused && !t.pdf_organizer && t.pdf_id > 0);
    assert(t.save_count == (if argv[3] == "continued" { 1 } else { 0 }));
    assert(pdf_doc.active_page == 0 && pdf_doc.pages[0].rotation_deg == 0);
    let index = pdf::free_text_index(pdf_doc,0,t.pdf_id);
    assert(index >= 0);
    let a = pdf_doc.annotations[index];
    assert(!a.placeholder && a.text.len > 0 && t.pdf_caret == a.text.len && t.pdf_anchor == t.pdf_caret);
    var fonts = kgpui_window::FontBundle { .. };
    var frame = raster::Canvas { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(frame,fonts));
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    let spec = koffice_surface::PdfSurfaceSpec { width:1280,height:900,.. };
    let _,_,pw,ph,left,top = koffice_surface::pdf_layout(spec,pdf_doc);
    let pen = raster::measure_canvas_text(frame,a.text[..],12);
    let x = left + (a.x * pw) as i64 + 4 + pen;
    let y = top + (a.y * ph) as i64 + 2;
    let pal = kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_PDF);
    assert(pen > 0 && x < frame.width && y+15 <= frame.height);
    for row in 15 {
        let px = raster::get_pixel(frame,x,y+row);
        assert(px.r == pal.accent.r && px.g == pal.accent.g && px.b == pal.accent.b);
    }
    print(a.text[..]);
}
