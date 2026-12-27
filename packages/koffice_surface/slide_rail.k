// The visible thumbnails, insertion boundary and hit boxes share one layout.
namespace koffice_surface;
import std;
import kgpui;
import .office_ribbon;

const SLIDE_ADD: i64 = -2;

struct SlideRail {
    width: i64,
    inset: i64,
    stride: i64,
    top: i64,
    bottom: i64,
    start: i64,
    end: i64,
    add_top: i64,
}

fn slide_rail_width(width: i64) -> i64 {
    return if width > 1120 { 184 } else if width > 640 { 160 } else { 0 };
}

fn slide_rail(width: i64, height: i64, collapsed: bool, count: i64, first: i64, reveal: i64 = -1) -> SlideRail {
    let lo = office_layout(width,height,collapsed,kgpui_theme::SURFACE_PRESENTATION);
    let x = slide_rail_width(width);
    let top = lo.workspace.y+10;
    let end = lo.status_bar.y;
    let inset = if x == 160 { 4 } else { 8 };
    let stride = if x == 160 { 85 } else { 95 };
    let rows = if x == 0 { 0 } else { max(0,(end-top+2)/stride) };
    let limit = max(0,count-rows);
    var start = if rows > 0 { clamp(first,0,limit) } else { 0 };
    if reveal >= 0 && reveal < count && rows > 0 {
        start = clamp(start,max(0,reveal-rows+1),min(reveal,limit));
    }
    let last = min(count,start+rows);
    let add = top+(last-start)*stride+4;
    let available = x > 0 && last == count && add+34 < end;
    return SlideRail { width:x, inset:inset, stride:stride, top:top, bottom:end, start:start, end:last, add_top: if available { add } else { -1 } };
}

fn slide_rail_hit(rail: SlideRail, x: i64, y: i64) -> i64 {
    if x < rail.inset || x >= rail.width-rail.inset-1 || y < rail.top || y >= rail.bottom { return -1; }
    if rail.add_top >= 0 && x >= rail.inset+26 && x < rail.width-rail.inset-6 && y >= rail.add_top && y < rail.add_top+34 { return SLIDE_ADD; }
    let row = rail.start+(y-rail.top)/rail.stride;
    if row >= rail.end || (y-rail.top)%rail.stride >= rail.stride-2 { return -1; }
    return row;
}

fn slide_drop_slot(rail: SlideRail, x: i64, y: i64) -> i64 {
    if x < 0 || x >= rail.width || y < rail.top || y >= rail.bottom { return -1; }
    return min(rail.end,rail.start+(y-rail.top+rail.stride/2)/rail.stride);
}
