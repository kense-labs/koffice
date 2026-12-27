// Time-based modal transitions. Input always belongs to the target state.
// Keep the last presented pixels only during a transition, never across files.
namespace dialog_motion;
import std;
import koffice_raster;
import kgpui.native_host;

struct Transition {
    tab: i64 = -1,
    dialog: i64 = 0,
    width: i64 = 0,
    height: i64 = 0,
    start_ms: i64 = 0,
    duration_ms: i64 = 0,
    source: u8[>..] = [],
}

fn duration(before: i64, after: i64, reduced: bool, same_view: bool) -> i64
    requires ids: before >= 0 && after >= 0
    ensures reduced_immediate: !reduced || result == 0
    ensures isolated: same_view || result == 0
    ensures enter: (result == 160) == (!reduced && same_view && before == 0 && after > 0)
    ensures leave: (result == 200) == (!reduced && same_view && before > 0 && after == 0)
    ensures known: result == 0 || result == 160 || result == 200
{
    if reduced || !same_view { return 0; }
    if before == 0 && after > 0 { return 160; }
    if before > 0 && after == 0 { return 200; }
    return 0;
}

fn elapsed(start: i64, now: i64, limit: i64) -> i64
    requires clocks: start >= 0 && now >= 0 && limit >= 0 && limit <= 200
    ensures bounded: result >= 0 && result <= limit
    ensures finished: now < start || now-start < limit || result == limit
    ensures active: now < start || now-start >= limit || result == now-start
    ensures rollback: now >= start || result == limit
{
    if now < start || now-start >= limit { return limit; }
    return now-start;
}

fn reset(t: Transition&) {
    t.duration_ms = 0;
    t.source.clear();
}

// 'pixels' is the last screen sent to KGPUI. Reversing direction uses that
// exact intermediate frame as its origin, avoiding a jump to full opacity.
fn update(t: Transition&, tab: i64, dialog: i64, reduced: bool, now: i64,
          frame: const raster::Canvas&, pixels: u8[>..]&) -> bool {
    if frame.width < 1 || frame.width > 4096 || frame.height < 1 || frame.height > 4096 ||
       frame.stride != frame.width*4+1 || frame.pixels.len != frame.height*frame.stride ||
       now < 0 || dialog < 0 { return false; }
    let size = frame.width*frame.height*4;
    let same = tab >= 0 && t.tab == tab && t.width == frame.width && t.height == frame.height && pixels.len == size;
    if reduced || !same || t.dialog != dialog {
        reset(t);
        t.duration_ms = duration(t.dialog,dialog,reduced,same);
        t.start_ms = now;
        if t.duration_ms > 0 { t.source.append(pixels[..]); }
    }
    t.tab = tab;
    t.dialog = dialog;
    t.width = frame.width;
    t.height = frame.height;
    let ms = elapsed(t.start_ms,now,t.duration_ms);
    if ms >= t.duration_ms {
        reset(t);
        return kgpui_native::canvas_to_tight_rgba(frame,pixels);
    }
    if t.source.len != size { return false; }
    let span = t.duration_ms;
    for y in frame.height {
        let base = y*(frame.stride-1);
        let row = base+y+1;
        for x in frame.stride-1 {
            let old: i64 = t.source[base+x];
            let next: i64 = frame.pixels[row+x];
            if old == next { pixels[base+x] = t.source[base+x]; continue; }
            pixels[base+x] = ((old*(span-ms)+next*ms+span/2)/span) as! u8;
        }
    }
    return true;
}
