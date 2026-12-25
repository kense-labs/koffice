import std;
import koffice_raster;

fn test_raster_canvas_and_png_encoding() {
    var c = raster::Canvas { .. };
    assert(raster::init(c, 64, 32, raster::hex(0xE6E6E6)));
    assert(c.width == 64 && c.height == 32);
    raster::fill_rect(c, 4, 4, 20, 10, raster::hex(0x107C41));
    let px = raster::get_pixel(c, 10, 8);
    assert(px.r == 0x10 && px.g == 0x7C && px.b == 0x41 && px.a == 255);
    let bg = raster::get_pixel(c, 0, 0);
    assert(bg.r == 0xE6 && bg.g == 0xE6 && bg.b == 0xE6);

    var png: u8[>..] = [];
    assert(raster::encode_png(c, png));
    assert(png.len > 32);
    assert(png[0] == 137 && png[1] == 80 && png[2] == 78 && png[3] == 71);
}
