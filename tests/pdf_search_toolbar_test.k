import std;
import os;
import kgpui;
import koffice_pdf;
import koffice_raster;
import koffice_surface;

fn test_pdf_search_chevrons_follow_the_previous_and_next_hit_targets() {
    var bytes: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",bytes));
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],doc));
    let palette = kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_PDF);
    for n in 4 {
        let width = if n < 2 { 375 } else { 1280 };
        let scale = 1+n%2;
        var frame = raster::Canvas { dpr:scale,.. };
        assert(raster::init(frame,width,80,palette.panel));
        var tab = koffice_workspace::TabEntry { .. };
        let x,y,w = koffice_surface::pdf_search_rect(width,tab.pdf_search);
        let previous = x+w-36;
        let next = x+w-12;
        var spec = koffice_surface::PdfSurfaceSpec { width:width,height:480,readonly:true,.. };
        koffice_surface::pdf_toolbar(frame,spec,doc,100);
        assert(raster::get_pixel(frame,previous*scale,(y+13)*scale).r == palette.muted.r);
        assert(raster::get_pixel(frame,next*scale,(y+17)*scale).r == palette.muted.r);
        tab.pdf_search.query.append("e");
        koffice_workspace::pdf_find(tab,doc,false);
        assert(tab.pdf_search.current == 1 && tab.pdf_search.count > 2);
        spec.search = tab.pdf_search;
        spec.readonly = false;
        koffice_surface::pdf_toolbar(frame,spec,doc,100);
        for i in 2 {
            let cx = if i == 0 { previous } else { next };
            let tip = if i == 0 { y+13 } else { y+17 };
            let edge = if i == 0 { y+17 } else { y+13 };
            assert(raster::get_pixel(frame,cx*scale,tip*scale).r == palette.ink.r);
            assert(raster::get_pixel(frame,cx*scale,edge*scale).r == palette.panel_soft.r);
            assert(raster::get_pixel(frame,(cx-4)*scale,edge*scale).r == palette.ink.r);
            assert(raster::get_pixel(frame,(cx+4)*scale,edge*scale).r == palette.ink.r);
        }
        let up,_ = koffice_workspace::pdf_click(tab,doc,width,480,previous,y+15,true);
        assert(up && tab.pdf_search.current == tab.pdf_search.count);
        let down,_ = koffice_workspace::pdf_click(tab,doc,width,480,next,y+15,true);
        assert(down && tab.pdf_search.current == 1 && !doc.dirty);
    }
}
