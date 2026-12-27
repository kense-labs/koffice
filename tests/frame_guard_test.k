import std;
import kgpui.native_host;
import koffice_policy;
import koffice_raster;

fn test_native_canvas_strides_and_present_guard() {
    for i in 4096 {
        assert(policy::rgba_row_stride(i + 1) == (i + 1) * 4 + 1);
    }
    for i in 8 {
        assert(policy::present_allowed((i & 1) != 0, (i & 2) != 0, (i & 4) != 0) == (i == 7));
    }
    var c = raster::Canvas { .. };
    var buf: u8[>..] = [];
    assert(raster::init(c, 2, 3, raster::rgb(15, 34, 92)));
    assert(kgpui_native::canvas_to_tight_rgba(c, buf));
    assert(buf.len == 24 && buf[8] == 15 && buf[21] == 34 && buf[22] == 92 && buf[23] == 255);
    c.stride--;
    assert(!kgpui_native::canvas_to_tight_rgba(c, buf) && buf.len == 0);
    c.stride++;
    c.pixels.pop();
    assert(!kgpui_native::canvas_to_tight_rgba(c, buf));
    var win = kgpui_native::NativeWindow { .. };
    assert(!kgpui_native::present_canvas(win, c, buf));
    assert(win.frames_presented == 0);
}

fn test_retina_logical_clipping_and_physical_frame() {
    var c = raster::Canvas { dpr: 2, .. };
    let white = raster::rgb(255, 255, 255);
    let black = raster::rgb(0, 0, 0);
    assert(raster::init(c, 100, 50, white));
    assert(c.width == 200 && c.height == 100 && c.stride == 801);
    raster::fill_rect(c, 99, 49, 10, 10, black);
    assert(raster::count_non_bg_pixels(c, 0, 0, 200, 100, white) == 4);
    assert(!raster::init(c, 2049, 10, white));
    c.dpr = 0;
    assert(!raster::init(c, 1, 1, white));
}
