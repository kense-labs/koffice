import std;
import koffice_raster;

fn test_button_corner_coverage_and_opacity() {
    for i in 2 {
        let d = i+1;
        var c = raster::Canvas { dpr: d, .. };
        assert(raster::init(c, 60, 32, raster::hex(0xffffff)));
        raster::fill_rounded_rect(c,4,3,52,26,8,raster::rgba(0,0,0,128));
        var partial = 0;
        for y in 8*d {
            for x in 8*d {
                let value = raster::get_pixel(c,4*d+x,3*d+y).r;
                assert(value == raster::get_pixel(c,56*d-1-x,3*d+y).r);
                assert(value == raster::get_pixel(c,4*d+x,29*d-1-y).r);
                assert(value >= 127);
                if value > 127 && value < 255 { partial++; }
            }
        }
        assert(partial >= 4*d);
        assert(raster::get_pixel(c,4*d,3*d).r == 255);
        assert(raster::get_pixel(c,30*d,3*d).r == 127);
        assert(raster::get_pixel(c,30*d,3*d-1).r == 255);
    }
}

fn test_toolbar_lines_clipped_reversed_and_crisp() {
    for i in 2 {
        let d = i+1;
        var c = raster::Canvas { dpr: d, .. };
        var rev = raster::Canvas { dpr: d, .. };
        let ink = raster::hex(0xffffff);
        assert(raster::init(c,32,32,raster::hex(0)));
        assert(raster::init(rev,32,32,raster::hex(0)));
        raster::draw_line(c,-3,1,27,16,ink);
        raster::draw_line(rev,27,16,-3,1,ink);
        assert(c.pixels[..] == rev.pixels[..]);
        var partial = 0;
        for x in 25*d {
            for y in 18*d {
                let value = raster::get_pixel(c,x,y).r;
                if value > 0 && value < 255 { partial++; }
            }
        }
        assert(partial >= 20*d);
        raster::draw_line(c,2,25,29,25,ink);
        for x in 28*d {
            assert(raster::get_pixel(c,2*d+x,25*d-1).r == 0);
            assert(raster::get_pixel(c,2*d+x,26*d-1).r == 255);
            assert(raster::get_pixel(c,2*d+x,26*d).r == 0);
        }
    }
}

fn test_toolbar_arrows_mirror_and_search_is_hollow() {
    for i in 2 {
        let d = i+1;
        var c = raster::Canvas { dpr: d, .. };
        let ink = raster::hex(0xffffff);
        assert(raster::init(c,48,16,raster::hex(0)));
        raster::draw_icon(c,raster::ICON_UNDO,0,0,16,ink);
        raster::draw_icon(c,raster::ICON_REDO,16,0,16,ink);
        raster::draw_icon(c,raster::ICON_SEARCH,32,0,16,ink);
        var partial = 0;
        for y in 16*d {
            for x in 16*d {
                let v = raster::get_pixel(c,x,y).r;
                assert(v == raster::get_pixel(c,32*d-1-x,y).r);
                if v > 0 && v < 255 { partial++; }
            }
        }
        assert(partial >= 8*d);
        assert(raster::get_pixel(c,38*d,6*d).r == 0);
    }
}
