// Alignment choices reuse the sheet toolbar commands, including range history.
namespace sheet_format;
import std;
import kgpui;
import koffice_raster;
import koffice_ui;

const DISMISS: i64 = 7;

fn columns(width: i64) -> i64
    requires viewport: width >= 320 && width <= 4096
    ensures readable: result >= 88 && result <= 124
    ensures inside: 3*result+48 <= width
    ensures wide: width < 420 || result == 124
{
    if width >= 420 { return 124; }
    return (width-48)/3;
}

fn geometry(w: i64, h: i64) -> i64,i64,i64 {
    let span = columns(clamp(w,320,4096));
    return (w-3*span)/2,(h-184)/2,span;
}

fn hit(w: i64, h: i64, x: i64, y: i64) -> i64 {
    let left,top,span = geometry(w,h);
    let dx = x-left;
    let dy = y-top;
    if dy >= 6 && dy < 38 && dx >= 3*span-64 && dx < 3*span { return DISMISS; }
    if dx < 0 || dx >= span*3 || dx%span >= span-4 { return 0; }
    if dy >= 60 && dy < 96 { return 1+dx/span; }
    if dy >= 132 && dy < 168 { return 4+dx/span; }
    return 0;
}

fn input(o: ui_dialogs::OverlayState&, ev: const kgpui_input::UiEvent&, w: i64, h: i64) -> i64 {
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN { return hit(w,h,ev.x,ev.y); }
    if ev.kind != kgpui_input::EVT_KEY_DOWN { return 0; }
    let key = ev.key[..];
    if key == "Escape" { return DISMISS; }
    if ev.mods != 0 && ev.mods != kgpui_input::MOD_SHIFT { return 0; }
    if key == "Tab" || key == "ArrowLeft" || key == "ArrowRight" {
        let _ = ui_dialogs::trap_focus_step(o,key == "ArrowLeft" || (key == "Tab" && ev.mods != 0));
    } else if (key == "ArrowUp" || key == "ArrowDown") && o.focus_index < 6 {
        o.focus_index = (o.focus_index+3)%6;
    } else if key == "Enter" || key == " " || key == "Space" { return o.focus_index+1; }
    return 0;
}

fn render(c: raster::Canvas&, w: i64, h: i64, p: kgpui_theme::Palette, en: bool, focus: i64) {
    let left,top,span = geometry(w,h);
    let right = left+3*span;
    raster::fill_rounded_rect(c,left-12,top,3*span+24,184,8,p.panel);
    raster::stroke_rect(c,left-12,top,3*span+24,184,1,p.line_strong);
    raster::draw_text(c,left,top+11,if en { "Format Cells" } else { "设置单元格格式" },15,p.ink);
    raster::draw_text(c,right-56,top+13,if en { "Close" } else { "关闭" },12,p.accent);
    if focus == 6 { raster::stroke_rect(c,right-64,top+6,64,32,2,p.accent); }
    raster::draw_text(c,left,top+38,if en { "Horizontal" } else { "水平对齐" },12,p.muted);
    raster::draw_text(c,left,top+110,if en { "Vertical" } else { "垂直对齐" },12,p.muted);
    let labels: const u8[:][6] = if en { ["Left","Center","Right","Top","Middle","Bottom"] }
        else { ["左对齐","居中","右对齐","顶端","垂直居中","底端"] };
    for label,i in labels {
        let x = left+(i%3)*span;
        let y = top+60+(i/3)*72;
        raster::fill_rounded_rect(c,x,y,span-4,36,5,p.panel_soft);
        if focus == i { raster::stroke_rect(c,x,y,span-4,36,2,p.accent); }
        raster::draw_text(c,x+(span-4-raster::measure_canvas_text(c,label,13))/2,y+10,label,13,p.ink);
    }
}
