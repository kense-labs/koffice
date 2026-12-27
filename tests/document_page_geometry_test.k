import std;
import koffice_docx;
import koffice_raster;
import kgpui;
import koffice_surface;

fn check_page_edges(mode: i64, dpr: i64, zoom: i64, left: i64, right: i64, margin: i64) {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"页面","Li");
    let text = "甲乙";
    writer::add_paragraph(doc,text,24);
    let spec = koffice_surface::DocumentSurfaceSpec {
        width:1194, height:520, zoom_pct:zoom, theme_mode:mode, caret_paragraph:1, ..
    };
    let pal = kgpui_theme::palette(mode,kgpui_theme::SURFACE_DOCUMENT);
    var fonts = kgpui_window::FontBundle { .. };
    var canvas = raster::Canvas { dpr:dpr, .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(canvas,fonts));
    assert(koffice_surface::render_document_surface(canvas,spec,doc));
    let y = 139 + margin;
    let x = left + margin;
    let end = right - margin;
    assert(raster::count_non_bg_pixels(canvas,left*dpr,139*dpr,dpr,200*dpr,pal.line) == 0);
    assert(raster::count_non_bg_pixels(canvas,(right-1)*dpr,139*dpr,dpr,200*dpr,pal.line) == 0);
    assert(raster::count_non_bg_pixels(canvas,(left+1)*dpr,140*dpr,(right-left-2)*dpr,dpr,pal.page_sheet) == 0);
    assert(raster::count_non_bg_pixels(canvas,x*dpr,y*dpr,dpr,20*dpr,pal.blue) == 0);
    assert(raster::count_non_bg_pixels(canvas,(x+1)*dpr,y*dpr,40*dpr,20*dpr,pal.page_sheet) > 0);
    let before,_ = koffice_surface::document_hit_canvas(canvas,spec,doc,x-1,y);
    let first,a = koffice_surface::document_hit_canvas(canvas,spec,doc,x,y);
    let last,b = koffice_surface::document_hit_canvas(canvas,spec,doc,end-1,y);
    let after,_ = koffice_surface::document_hit_canvas(canvas,spec,doc,end,y);
    assert(before == 0 && first == 1 && a == 0);
    assert(last == 1 && b == text.len && after == 0);
}

fn test_document_page_edges_are_snapped_after_centering() {
    // A4 at 90% spans [239.7, 954.3) and at 125% spans [100.75, 1093.25).
    check_page_edges(kgpui_theme::THEME_DARK,2,90,240,954,86);
    check_page_edges(kgpui_theme::THEME_LIGHT,1,125,101,1093,120);
}

fn test_document_overflow_keeps_leading_inset_and_full_page_width() {
    let doc = writer::WriterDocument { .. };
    let spec = koffice_surface::DocumentSurfaceSpec { width:471, zoom_pct:90, .. };
    let g = koffice_surface::document_geometry(spec,doc,1);
    assert(g.px == 12 && g.pw == 715);
}
