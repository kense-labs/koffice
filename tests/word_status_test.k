import std;
import koffice_surface;
import kgpui;
import koffice_raster;

fn test_status_keeps_whole_numbers_and_dirty_marker() {
    var fonts = kgpui_window::FontBundle { .. };
    var c = raster::Canvas { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(c,fonts));
    var out: u8[>..] = [];
    koffice_surface::word_status_text(c,140,false,false,1,1,18,out);
    assert(out[..] == "1/1 页    字数：18");
    koffice_surface::word_status_text(c,111,true,true,12345,12345,999999,out);
    assert(out[..] == "* 12345/12345");
    koffice_surface::word_status_text(c,600,false,true,2,7,18,out);
    assert(out[..] == "第 2 页，共 7 页    字数：18     未保存");
    for i in 3777 {
        let w = 320+i;
        let minus,_,_,_ = koffice_surface::zoom_geometry(w,w <= 420);
        let space = koffice_surface::word_status_space(minus,w-290,w > 420);
        assert(space >= 111 && space+12 <= minus-16);
        if w > 420 { assert(space+12 == w-298); }
    }
}

fn test_page_layout_label_tracks_the_wide_review_target() {
    for lang in 2 {
        let compact = koffice_surface::word_tabs(959,lang == 1,0);
        let wide = koffice_surface::word_tabs(960,lang == 1,0);
        let extra = if lang == 1 { 33 } else { 26 };
        assert(wide.left[2] == compact.left[2] && wide.right[2] == compact.right[2]+extra);
        assert(wide.left[4] == compact.left[4]+extra);
        assert(koffice_surface::word_tab_hit(wide,if lang == 1 { 405 } else { 316 },18) == 4);
    }
}
