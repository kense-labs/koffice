// Reference ink for the SDK toolbar. Draw the labels independently of the
// editor, storage protocol and save button, including their background pixels.
import std;
import kgpui;
import koffice_raster;

fn main() {
    let argv = args();
    assert(argv.len == 2);
    var canvas = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(canvas,fonts));
    let pal = kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_PDF);
    var pixels: u8[>..] = [];
    for i in 5 {
        let label = if i == 0 { "Save failed" } else if i == 1 { "Saved" }
                    else if i == 2 { "保存失败" } else { "已保存" };
        assert(raster::init(canvas,67,30,pal.panel));
        if i == 4 {
            let margin = raster::button_text(canvas,0,0,67,30,"Save",13,pal.body,false,false,16);
            raster::draw_icon(canvas,raster::ICON_SAVE,margin-2,8,14,pal.body);
        } else {
            let width = raster::measure_canvas_text(canvas,label,11);
            assert(width > 0 && width <= 63);
            raster::button_text(canvas,0,0,67,30,label,11,if i % 2 == 0 { pal.red } else { pal.body });
        }
        var ink = 0;
        for y in 20 {
            for x in 63 {
                let p = raster::get_pixel(canvas,2+x,5+y);
                pixels.push(p.r);
                pixels.push(p.g);
                pixels.push(p.b);
                pixels.push(p.a);
                if p.r != pal.panel.r || p.g != pal.panel.g || p.b != pal.panel.b { ink++; }
            }
        }
        assert(ink > 20);
    }
    assert(write_file_atomic(argv[1],pixels[..]));
}
