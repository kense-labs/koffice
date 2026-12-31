import std;
import koffice_raster;
import koffice_surface;
import koffice_pptx;
import kgpui;

fn same_panel_pixel(actual: raster::Rgba, expected: raster::Rgba) -> bool {
    return actual.r == expected.r && actual.g == expected.g && actual.b == expected.b && actual.a == expected.a;
}

fn test_notes_edges_match_hit_bounds_and_focus_at_each_density() {
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    pptx::add_slide(deck,pptx::LAYOUT_BLANK);
    let widths: i64[3] = [505,810,1536];
    for width in widths {
        for i in 2 {
            let spec = koffice_surface::PresentationSurfaceSpec {
                width: width, height: 765,
                theme_mode: if i == 0 { kgpui_theme::THEME_LIGHT } else { kgpui_theme::THEME_DARK },
                ribbon_collapsed: i == 1, zoom_pct: 77, ..
            };
            let g = koffice_surface::slide_geometry(spec,deck);
            let x = g.notes_left+g.notes_width/2;
            let y = g.notes_top+g.notes_height-1;
            assert(g.notes_visible && g.notes_width <= 1050);
            // Empty notes use the compact 28px footer. Populated or focused
            // notes retain the full panel height.
            assert(g.notes_height == 28 || g.notes_height == 83 || g.notes_height == 84);
            assert(g.top+g.page_height < g.notes_top);
            assert(koffice_surface::notes_hit(spec,deck,x,y));
            assert(!koffice_surface::notes_hit(spec,deck,x,y+1));
            assert(!koffice_surface::notes_hit(spec,deck,x,g.notes_top-1));
            assert(!koffice_surface::notes_hit(spec,deck,g.notes_left-1,y));
            assert(!koffice_surface::notes_hit(spec,deck,g.notes_left+g.notes_width,y));
            let pal = kgpui_theme::palette(spec.theme_mode,kgpui_theme::SURFACE_PRESENTATION);
            let d = i+1;
            var c = raster::Canvas { dpr: d, .. };
            assert(koffice_surface::render_presentation_surface(c,spec,deck));
            for offset in d {
                assert(same_panel_pixel(raster::get_pixel(c,x*d,y*d+offset),pal.line));
            }
            assert(same_panel_pixel(raster::get_pixel(c,x*d,y*d-1),pal.panel));
            let rail = koffice_surface::slide_rail_width(width);
            if rail > 0 { assert(same_panel_pixel(raster::get_pixel(c,rail*d-1,y*d),pal.line)); }
            var focused = spec;
            focused.notes_focused = true;
            assert(koffice_surface::render_presentation_surface(c,focused,deck));
            let fg = koffice_surface::slide_geometry(focused,deck);
            let fx = fg.notes_left+fg.notes_width/2;
            let fy = fg.notes_top+fg.notes_height-1;
            assert(same_panel_pixel(raster::get_pixel(c,fx*d,fy*d),pal.accent));
            assert(koffice_surface::notes_hit(focused,deck,fx,fy));
        }
    }
}

fn test_notes_visibility_and_mobile_bottom_spacing() {
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    pptx::add_slide(deck,pptx::LAYOUT_BLANK);
    var spec = koffice_surface::PresentationSurfaceSpec { width: 512, height: 765, .. };
    let g = koffice_surface::slide_geometry(spec,deck);
    let lo = koffice_surface::office_layout(spec.width,spec.height,false,kgpui_theme::SURFACE_PRESENTATION);
    assert(g.notes_top+g.notes_height == lo.status_bar.y - (if g.notes_height == 28 { 8 } else { 12 }));
    let x = g.notes_left+g.notes_width/2;
    assert(koffice_surface::notes_hit(spec,deck,x,g.notes_top+20));
    spec.show_notes = false;
    assert(!koffice_surface::notes_hit(spec,deck,x,g.notes_top+20));
    spec.show_notes = true;
    deck.view_mode = pptx::VIEW_SORTER;
    assert(!koffice_surface::notes_hit(spec,deck,x,g.notes_top+20));
}
