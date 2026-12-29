// Pure-K viewport scrollbar geometry (formally verified) and rendering.
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;

const SCROLLBAR_THICKNESS: i64 = 10;
const SCROLLBAR_MIN_THUMB: i64 = 24;

// Compute thumb length in logical pixels, bounded cleanly inside [min_thumb, track_len].
fn scrollbar_thumb_size(track_len: i64, viewport: i64, content: i64) -> i64
    requires valid: track_len >= 16 && track_len <= 8192 && viewport >= 1 && viewport <= 1000000 && content >= 1 && content <= 10000000
    ensures bounded: result >= 16 && result <= track_len
{
    if content <= viewport { return track_len; }
    let floor_len = if track_len < SCROLLBAR_MIN_THUMB { track_len } else { SCROLLBAR_MIN_THUMB };
    let raw = (track_len * viewport) / content;
    if raw < floor_len { return floor_len; }
    if raw > track_len { return track_len; }
    return raw;
}

// Compute thumb start offset within [0, track_len - thumb_len].
fn scrollbar_thumb_pos(track_len: i64, thumb_len: i64, max_scroll: i64, offset: i64) -> i64
    requires valid: track_len >= 16 && track_len <= 8192 && thumb_len >= 16 && thumb_len <= track_len && max_scroll >= 0 && max_scroll <= 10000000 && offset >= 0 && offset <= 10000000
    ensures bounded: result >= 0 && result + thumb_len <= track_len
{
    let travel = track_len - thumb_len;
    if travel <= 0 || max_scroll <= 0 { return 0; }
    let clamped = if offset > max_scroll { max_scroll } else { offset };
    let pos = (clamped * travel) / max_scroll;
    if pos < 0 { return 0; }
    if pos > travel { return travel; }
    return pos;
}

// Map pointer coordinate along track back into logical scroll offset [0, max_scroll].
fn scrollbar_drag_offset(track_len: i64, thumb_len: i64, max_scroll: i64, rel_pos: i64) -> i64
    requires valid: track_len >= 16 && track_len <= 8192 && thumb_len >= 16 && thumb_len <= track_len && max_scroll >= 0 && max_scroll <= 10000000 && rel_pos >= -4096 && rel_pos <= 16384
    ensures bounded: result >= 0 && result <= max_scroll
{
    let travel = track_len - thumb_len;
    if travel <= 0 || max_scroll <= 0 { return 0; }
    let half = thumb_len / 2;
    let centered = rel_pos - half;
    if centered <= 0 { return 0; }
    if centered >= travel { return max_scroll; }
    let off = (centered * max_scroll) / travel;
    if off < 0 { return 0; }
    if off > max_scroll { return max_scroll; }
    return off;
}

fn v_scrollbar_hit(x: i64, y: i64, h: i64, px: i64, py: i64) -> bool {
    return h >= 16 && px >= x - 2 && px < x + SCROLLBAR_THICKNESS + 2 && py >= y && py < y + h;
}

fn h_scrollbar_hit(x: i64, y: i64, w: i64, px: i64, py: i64) -> bool {
    return w >= 16 && px >= x && px < x + w && py >= y - 2 && py < y + SCROLLBAR_THICKNESS + 2;
}

fn draw_v_scrollbar(c: raster::Canvas&, x: i64, y: i64, h: i64, viewport: i64, content: i64, offset: i64,
                    pal: kgpui_theme::Palette, active: bool = false) {
    if h < 16 || content <= viewport || viewport < 1 { return; }
    let track = min(h, 8192);
    let vp = min(viewport, 1000000);
    let ct = min(content, 10000000);
    let max_sc = max(0, ct - vp);
    let off = clamp(offset, 0, max_sc);
    let thumb = scrollbar_thumb_size(track, vp, ct);
    let pos = scrollbar_thumb_pos(track, thumb, max_sc, off);
    let track_bg = if pal.dark { raster::rgba(255, 255, 255, 10) } else { raster::rgba(15, 23, 42, 12) };
    let thumb_fg = if active {
        if pal.dark { raster::rgba(203, 213, 225, 190) } else { raster::rgba(100, 116, 139, 185) }
    } else {
        if pal.dark { raster::rgba(148, 163, 184, 120) } else { raster::rgba(100, 116, 139, 110) }
    };
    raster::fill_rounded_rect(c, x, y, SCROLLBAR_THICKNESS, track, 5, track_bg);
    raster::fill_rounded_rect(c, x + 2, y + pos, SCROLLBAR_THICKNESS - 4, thumb, 3, thumb_fg);
}

fn draw_h_scrollbar(c: raster::Canvas&, x: i64, y: i64, w: i64, viewport: i64, content: i64, offset: i64,
                    pal: kgpui_theme::Palette, active: bool = false) {
    if w < 16 || content <= viewport || viewport < 1 { return; }
    let track = min(w, 8192);
    let vp = min(viewport, 1000000);
    let ct = min(content, 10000000);
    let max_sc = max(0, ct - vp);
    let off = clamp(offset, 0, max_sc);
    let thumb = scrollbar_thumb_size(track, vp, ct);
    let pos = scrollbar_thumb_pos(track, thumb, max_sc, off);
    let track_bg = if pal.dark { raster::rgba(255, 255, 255, 10) } else { raster::rgba(15, 23, 42, 12) };
    let thumb_fg = if active {
        if pal.dark { raster::rgba(203, 213, 225, 190) } else { raster::rgba(100, 116, 139, 185) }
    } else {
        if pal.dark { raster::rgba(148, 163, 184, 120) } else { raster::rgba(100, 116, 139, 110) }
    };
    raster::fill_rounded_rect(c, x, y, track, SCROLLBAR_THICKNESS, 5, track_bg);
    raster::fill_rounded_rect(c, x + pos, y + 2, thumb, SCROLLBAR_THICKNESS - 4, 3, thumb_fg);
}
