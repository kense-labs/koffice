import std;
import koffice_surface;
import koffice_raster;

fn paint(t: dialog_motion::Transition&, pixels: u8[>..]&, frame: const raster::Canvas&, id: i64, now: i64, reduced: bool, expected: i64) {
    assert(dialog_motion::update(t,0,id,reduced,now,frame,pixels));
    assert(pixels.len == frame.width*frame.height*4);
    for value,i in pixels {
        if i%4 == 3 { assert(value == 255); }
        else { assert(value == expected); }
    }
}

fn test_dialog_enter_exit_and_reduced_motion() {
    var t = dialog_motion::Transition { .. };
    var pixels: u8[>..] = [];
    var dark = raster::Canvas { .. };
    var light = raster::Canvas { .. };
    assert(raster::init(dark,9,7,raster::rgb(0,0,0)));
    assert(raster::init(light,9,7,raster::rgb(240,240,240)));
    paint(t,pixels,dark,0,0,false,0);
    paint(t,pixels,light,5,10,false,0);
    assert(t.duration_ms == 160);
    paint(t,pixels,light,5,90,false,120);
    paint(t,pixels,light,5,169,false,239);
    paint(t,pixels,light,5,170,false,240);
    assert(t.duration_ms == 0 && t.source.len == 0);
    paint(t,pixels,dark,0,180,false,240);
    assert(t.duration_ms == 200);
    paint(t,pixels,dark,0,280,false,120);
    paint(t,pixels,dark,0,379,false,1);
    paint(t,pixels,dark,0,380,false,0);
    assert(t.duration_ms == 0 && t.source.len == 0);
    paint(t,pixels,light,5,400,true,240);
    assert(t.duration_ms == 0 && t.source.len == 0);
    paint(t,pixels,dark,0,400,true,0);
    assert(t.duration_ms == 0 && t.source.len == 0);
}

fn test_interrupted_dialog_does_not_cross_views() {
    var t = dialog_motion::Transition { .. };
    var pixels: u8[>..] = [];
    var dark = raster::Canvas { .. };
    var light = raster::Canvas { .. };
    assert(raster::init(dark,8,4,raster::rgb(0,0,0)));
    assert(raster::init(light,8,4,raster::rgb(240,240,240)));
    paint(t,pixels,dark,0,0,false,0);
    paint(t,pixels,light,5,10,false,0);
    paint(t,pixels,light,5,90,false,120);
    paint(t,pixels,dark,0,90,false,120);
    paint(t,pixels,dark,0,190,false,60);
    paint(t,pixels,dark,0,195,true,0);
    paint(t,pixels,light,5,200,false,0);
    paint(t,pixels,light,5,199,false,240);
    paint(t,pixels,dark,0,201,false,240);
    assert(raster::init(dark,4,8,raster::rgb(0,0,0)));
    paint(t,pixels,dark,0,202,false,0);
    assert(t.source.len == 0);
    assert(raster::init(light,4,8,raster::rgb(240,240,240)));
    paint(t,pixels,light,5,203,false,0);
    assert(dialog_motion::update(t,1,0,false,204,dark,pixels));
    assert(t.duration_ms == 0 && t.source.len == 0 && pixels[0] == 0);
    dark.stride++;
    assert(!dialog_motion::update(t,1,0,false,205,dark,pixels));
}
