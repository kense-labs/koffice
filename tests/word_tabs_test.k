import std;
import koffice_surface;
import koffice_docx;
import koffice_raster;

fn test_word_tabs_all_supported_widths_and_locales() {
    for offset in 3777 {
        let w = 320+offset;
        for locale in 2 {
            var seen: bool[6] = [false;6];
            let base = koffice_surface::word_tabs(w,locale == 1,-1);
            assert(base.first == 0 && base.limit >= 0 && base.limit <= 5);
            for first in base.limit+1 {
                let t = koffice_surface::word_tabs(w,locale == 1,first);
                assert(t.first == first && t.left[first] == 82 && t.end <= w-36);
                for i in 6 {
                    if t.left[i] < 0 { continue; }
                    seen[i] = true;
                    assert(t.right[i]-t.left[i] >= 47 && t.right[i] <= t.end);
                    assert(koffice_surface::word_tab_hit(t,t.left[i],18) == i);
                    assert(koffice_surface::word_tab_hit(t,t.right[i]-1,18) == i);
                    assert(koffice_surface::word_tab_hit(t,t.right[i],18) != i);
                }
                if t.limit > 0 {
                    assert(koffice_surface::word_tab_hit(t,w-76,18) == koffice_surface::WORD_PREV_TAB);
                    assert(koffice_surface::word_tab_hit(t,w-49,18) == koffice_surface::WORD_NEXT_TAB);
                }
                assert(koffice_surface::word_tab_hit(t,w-18,18) == -1);
                assert(koffice_surface::word_tab_hit(t,90,36) == -1);
                assert(koffice_surface::word_tab_step(first,t.limit,true) == min(first+1,t.limit));
                assert(koffice_surface::word_tab_step(first,t.limit,false) == max(first-1,0));
            }
            for found in seen { assert(found); }
            let last = koffice_surface::word_tabs(w,locale == 1,40);
            assert(last.first == last.limit && last.right[5] > 0);
        }
        let span = koffice_surface::word_tool_width(w);
        assert(8+3*span <= w-8);
        for i in 3 {
            let x = 8+span*i;
            assert(koffice_surface::word_tool_hit(5,w,x,42) == 11+i);
            assert(koffice_surface::word_tool_hit(5,w,x+span-5,103) == 11+i);
            assert(koffice_surface::word_tool_hit(5,w,x+span-4,103) == 0);
            assert(koffice_surface::word_tool_hit(5,w,x,104) == 0);
        }
    }
}

fn test_word_heading_navigation_and_ruler_hit_testing() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"headings","Li");
    writer::add_heading(doc,1,"First");
    for _ in 70 { writer::add_paragraph(doc,"body",24); }
    writer::add_heading(doc,2,"Last");
    var spec = koffice_surface::DocumentSurfaceSpec { width: 375, height: 720, show_ruler: true, ribbon_tab: 3, .. };
    let c = raster::Canvas { .. };
    assert(koffice_surface::word_heading_target(doc,0,true) == 1);
    assert(koffice_surface::word_heading_target(doc,1,true) == 72);
    assert(koffice_surface::word_heading_target(doc,72,true) == 0);
    assert(koffice_surface::word_heading_target(doc,72,false) == 1);
    assert(koffice_surface::word_heading_target(doc,1,false) == 0);
    let y = koffice_surface::word_heading_scroll(c,spec,doc,72);
    assert(y > 1000);
    spec.scroll_y = y;
    // Near the end, scrolling stops at the page edge. The heading must still be clickable.
    var visible = false;
    for i in 34 {
        let row,_ = koffice_surface::document_hit_canvas(c,spec,doc,132,140+16*i);
        if row == 72 { visible = true; break; }
    }
    assert(visible);
    for _ in 45 { writer::add_paragraph(doc,"tail",24); }
    spec.scroll_y = koffice_surface::word_heading_scroll(c,spec,doc,72);
    let row,_ = koffice_surface::document_hit_canvas(c,spec,doc,132,154);
    assert(row == 72);
    assert(koffice_surface::word_fit_zoom(spec,doc,false) == 44);
    assert(koffice_surface::word_fit_zoom(spec,doc,true) == 44);
}
