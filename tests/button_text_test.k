import std;
import kgpui;
import koffice_raster;

fn test_button_text_ink_center_and_clipping() {
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts"));
    let labels: const u8[:][9] = ["文件","已保存","File","Apply","确定","Heading 1","B","I","文档 2"];
    for i in 2 {
        let d = i+1;
        var canvas = raster::Canvas { dpr:d,.. };
        assert(kgpui_window::attach_fonts(canvas,fonts));
        for label,k in labels {
            let w = if k == 5 { 64 } else { 53+k%2 };
            let h = 25+k%2;
            assert(raster::init(canvas,96,48,raster::hex(0)));
            raster::button_text(canvas,9,7,w,h,label,13,raster::hex(0xffffff),k == 5 || k == 6,k == 7);
            var left = canvas.width;
            var right = 0;
            var top = canvas.height;
            var bottom = 0;
            for y in canvas.height {
                for x in canvas.width {
                    if raster::get_pixel(canvas,x,y).r == 0 { continue; }
                    left = min(left,x);
                    top = min(top,y);
                    right = max(right,x+1);
                    bottom = max(bottom,y+1);
                }
            }
            assert(left < right && top < bottom);
            assert(left >= 9*d && right <= (9+w)*d && top >= 7*d && bottom <= (7+h)*d);
            assert(abs(left+right-(18+w)*d) <= 1);
            assert(abs(top+bottom-(14+h)*d) <= 1);
        }
        assert(raster::init(canvas,32,20,raster::hex(0)));
        raster::button_text(canvas,4,3,16,9,"Very long label",14,raster::hex(0xffffff));
        raster::button_text(canvas,0,0,32,20,"   ",12,raster::hex(0xffffff));
        for y in canvas.height {
            for x in canvas.width {
                if x < 4*d || x >= 20*d || y < 3*d || y >= 12*d {
                    assert(raster::get_pixel(canvas,x,y).r == 0);
                }
            }
        }
    }
}
