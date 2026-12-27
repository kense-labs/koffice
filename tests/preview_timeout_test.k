import std;
import os;
import koffice_docx;
import koffice_raster;

fn test_expired_preview_stops_before_converting_a_long_paragraph() {
    var canvas = raster::Canvas { .. };
    var font: u8[>..] = [];
    assert(read_file("assets/fonts/noto-sans-regular.ttf",font));
    assert(raster::attach_ttf_font(canvas,font[..]));
    var paragraph: u8[>..] = [];
    for _ in 4096 { paragraph.append("A👩"); }
    var text = str("existing");
    let deadline = clock_ns();
    assert(!office_preview::append_text(canvas,paragraph[..],text,deadline));
    assert(text[..] == "existing");
    let html = str("<main data-kind=\"word\"><p>",paragraph[..],"</p></main>");
    var png: u8[>..] = [];
    assert(office_preview::encode_html(html[..],canvas,deadline,png) == office_preview::TIMEOUT);
    assert(png.len == 0);
    assert(office_preview::encode_html(html[..],canvas,clock_ns()+30000000000,png) == office_preview::TOO_LARGE);
    assert(png.len == 0);
}
