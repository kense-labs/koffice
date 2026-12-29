import std;
import koffice_raster;

fn test_png_encode_decode_roundtrip_and_blit() {
    // Render a small Canvas, encode to PNG, decode back with pure-K decode_png, and verify pixel equality.
    var src = raster::Canvas { dpr: 1, .. };
    assert(raster::init(src, 16, 12, raster::rgb(240, 244, 248)));
    raster::fill_rect(src, 2, 2, 6, 5, raster::rgb(220, 38, 38));
    raster::fill_rect(src, 9, 5, 5, 4, raster::rgb(37, 99, 235));

    var png: u8[>..] = [];
    assert(raster::encode_png(src, png));

    var img = raster::Image { .. };
    assert(raster::decode_png(png[..], img));
    assert(img.width == 16 && img.height == 12);
    assert(img.pixels.len == 16 * 12 * 4);

    // Check red pixel at (3, 3) and blue pixel at (10, 6)
    let p_red = (3 * 16 + 3) * 4;
    assert(img.pixels[p_red] == 220 && img.pixels[p_red + 1] == 38 && img.pixels[p_red + 2] == 38 && img.pixels[p_red + 3] == 255);
    let p_blue = (6 * 16 + 10) * 4;
    assert(img.pixels[p_blue] == 37 && img.pixels[p_blue + 1] == 99 && img.pixels[p_blue + 2] == 235);

    // Tampered CRC must fail closed
    png[15] ^= 0xFF;
    var bad = raster::Image { .. };
    assert(!raster::decode_png(png[..], bad));

    // Bilinear scaled blit onto larger Canvas
    var dst = raster::Canvas { dpr: 1, .. };
    assert(raster::init(dst, 64, 48, raster::rgb(255, 255, 255)));
    assert(raster::blit_image_scaled(dst, img, 8, 6, 32, 24));
    let px = raster::get_pixel(dst, 14, 12);
    assert(px.r > 200 && px.g < 60 && px.b < 60);
}

fn test_bmp_decode_24bit() {
    // 2x2 24-bit bottom-up BMP (row stride = 8 bytes with 2 bytes padding)
    var bmp: u8[>..] = [];
    bmp.resize(54 + 16, 0);
    bmp[0] = 'B'; bmp[1] = 'M';
    bmp[2] = 70; // file size
    bmp[10] = 54; // pixel data offset
    bmp[14] = 40; // BITMAPINFOHEADER
    bmp[18] = 2;  // width = 2
    bmp[22] = 2;  // height = 2 (bottom-up)
    bmp[26] = 1;  // planes = 1
    bmp[28] = 24; // bpp = 24
    // Bottom row (y=1): pixel (0,1)=Blue(BGR:255,0,0), pixel (1,1)=Green(BGR:0,255,0)
    bmp[54] = 255; bmp[55] = 0; bmp[56] = 0;
    bmp[57] = 0; bmp[58] = 255; bmp[59] = 0;
    // Top row (y=0): pixel (0,0)=Red(BGR:0,0,255), pixel (1,0)=White
    bmp[62] = 0; bmp[63] = 0; bmp[64] = 255;
    bmp[65] = 255; bmp[66] = 255; bmp[67] = 255;

    var img = raster::Image { .. };
    assert(raster::decode_bmp(bmp[..], img));
    assert(img.width == 2 && img.height == 2);
    // (0,0) = Red
    assert(img.pixels[0] == 255 && img.pixels[1] == 0 && img.pixels[2] == 0);
    // (0,1) = Blue
    let b_off = 2 * 4;
    assert(img.pixels[b_off] == 0 && img.pixels[b_off + 1] == 0 && img.pixels[b_off + 2] == 255);
}

fn test_vector_paths_gradients_and_charts() {
    var c = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c, 320, 220, raster::rgb(255, 255, 255)));

    // Gradient fill check
    raster::fill_rect_gradient(c, 10, 10, 100, 20, raster::rgb(0, 0, 0), raster::rgb(200, 100, 50), false);
    let g_start = raster::get_pixel(c, 10, 15);
    let g_end = raster::get_pixel(c, 109, 15);
    assert(g_start.r == 0 && g_end.r == 200 && g_end.g == 100 && g_end.b == 50);

    // Cubic Bezier closed shape + AA check
    var p = raster::Path2D { .. };
    assert(raster::path_move_to(p, 20.0, 60.0));
    assert(raster::path_cubic_to(p, 50.0, 20.0, 90.0, 20.0, 110.0, 60.0, 16));
    assert(raster::path_line_to(p, 65.0, 110.0));
    raster::path_close(p);
    assert(raster::fill_path(c, p, raster::rgb(22, 163, 74), raster::FILL_NONZERO));
    assert(raster::count_antialiased_pixels(c, 15, 25, 100, 90, raster::rgb(255, 255, 255), raster::rgb(22, 163, 74)) > 10);

    // Render Bar, Line, and Pie charts
    let v1: f64[4] = [12.0, 28.0, 19.0, 35.0];
    let v2: f64[4] = [8.0, 22.0, 25.0, 30.0];

    var bar = raster::ChartSpec { kind: raster::CHART_BAR, x: 130, y: 10, width: 180, height: 95, .. };
    raster::chart_add_series(bar, raster::rgb(37, 99, 235), v1[..]);
    raster::chart_add_series(bar, raster::rgb(234, 88, 12), v2[..]);
    assert(raster::render_chart(c, bar));
    assert(raster::count_non_bg_pixels(c, 132, 12, 176, 91, raster::rgb(255, 255, 255)) > 400);

    var pie = raster::ChartSpec { kind: raster::CHART_PIE, x: 130, y: 115, width: 180, height: 95, .. };
    raster::chart_add_series(pie, raster::rgb(37, 99, 235), v1[..]);
    assert(raster::render_chart(c, pie));
    assert(raster::count_non_bg_pixels(c, 132, 117, 176, 91, raster::rgb(255, 255, 255)) > 400);
}
