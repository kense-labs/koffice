import std;
import kgpui;
import koffice_pdf;
import koffice_raster;
import koffice_surface;

fn same_color(a: raster::Rgba, b: raster::Rgba) -> bool {
    return a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a;
}

fn test_pdf_caret_scroll_selection_and_thumbnail_isolation() {
    var doc = pdf::PdfDocument { valid:true,.. };
    doc.pages.push(pdf::PdfPage { width_pt:500,height_pt:500,.. });
    doc.annotations.push(pdf::PdfAnnotation { id:1,kind:pdf::TOOL_FREETEXT,x:0.2,y:0.2,w:0.2,h:0.1,
        text:"ABCDEFGHIJKLMNOPQRSTUVWXYZ",.. });
    var c = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(c,fonts));
    let pal = kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_PDF);
    var spec = koffice_surface::PdfSurfaceSpec { editing:1,anchor_byte:26,caret_byte:26,.. };
    assert(koffice_surface::paint_pdf_page(c,spec,doc,0,doc.draw_cmds[..],1.0,500,500,pal,false));
    assert(raster::measure_canvas_text(c,doc.annotations[0].text[..],12) > 100);
    assert(same_color(raster::get_pixel(c,197,106),pal.accent));
    spec.caret_byte = 0;
    assert(koffice_surface::paint_pdf_page(c,spec,doc,0,doc.draw_cmds[..],1.0,500,500,pal,false));
    assert(same_color(raster::get_pixel(c,104,106),pal.accent));
    assert(same_color(raster::get_pixel(c,130,102),pal.panel_strong));
    assert(koffice_surface::paint_pdf_page(c,spec,doc,0,doc.draw_cmds[..],1.0,500,500,pal,true));
    assert(!same_color(raster::get_pixel(c,104,106),pal.accent));
    assert(!same_color(raster::get_pixel(c,130,102),pal.panel_strong));
}

fn test_pdf_caret_moves_on_graphemes_or_collapses_a_selection() {
    var tab = koffice_workspace::TabEntry { pdf_id:1,.. };
    var doc = pdf::PdfDocument { valid:true,.. };
    doc.pages.push(pdf::PdfPage { width_pt:500,height_pt:500,.. });
    doc.annotations.push(pdf::PdfAnnotation { id:1,kind:pdf::TOOL_FREETEXT,text:"甲👩‍💻B",.. });
    assert(koffice_workspace::pdf_move(tab,doc,"ArrowLeft",0));
    assert(tab.pdf_anchor == 14 && tab.pdf_caret == 14);
    assert(koffice_workspace::pdf_move(tab,doc,"ArrowLeft",2));
    assert(tab.pdf_anchor == 14 && tab.pdf_caret == 3);
    assert(koffice_workspace::pdf_move(tab,doc,"ArrowRight",0));
    assert(tab.pdf_anchor == 14 && tab.pdf_caret == 14);
    assert(koffice_workspace::pdf_move(tab,doc,"Home",0));
    assert(koffice_workspace::pdf_move(tab,doc,"ArrowRight",2));
    assert(tab.pdf_anchor == 0 && tab.pdf_caret == 3);
    assert(koffice_workspace::pdf_move(tab,doc,"ArrowLeft",0));
    assert(tab.pdf_anchor == 0 && tab.pdf_caret == 0);
}
