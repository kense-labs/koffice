// Pure-K 2D Vector Path Rasterizer & Linear Gradient Engine (Layer 0 Pure).
// Supports Bezier curves, polygon fills (non-zero & even-odd), thick AA strokes,
// circular arcs / pie wedges, and gradients for Office shapes, charts, and PDF.
namespace raster;
import std;
import math;
import koffice_policy;
import .canvas;
import .outline_raster;

const FILL_NONZERO: i64 = 0;
const FILL_EVENODD: i64 = 1;
const MAX_PATH_VERTS: i64 = 32768;

struct Vec2 {
    x: f64 = 0.0,
    y: f64 = 0.0,
}

root struct Path2D {
    xs: f64[>..] = [],
    ys: f64[>..] = [],
    starts: i64[>..] = [], // contour start vertex index
    closed: bool[>..] = [],
}

// Provably bounded linear interpolation for RGBA channel bytes.
fn lerp_channel(a: i64, b: i64, pos: i64, span: i64) -> i64
    requires valid: a >= 0 && a <= 255 && b >= 0 && b <= 255 && span >= 1 && pos >= 0 && pos <= span && span <= 4096
    ensures byte_range: result >= 0 && result <= 255
    ensures at_start: pos != 0 || result == a
    ensures at_end: pos != span || result == b
{
    if pos == 0 { return a; }
    if pos == span { return b; }
    let v = (a * (span - pos) + b * pos) / span;
    if v < 0 { return 0; }
    if v > 255 { return 255; }
    return v;
}

// Provably bounded intersection of a clip rectangle against canvas bounds.
fn clip_span_valid(x0: i64, x1: i64, limit: i64) -> bool
    requires valid_limit: limit >= 1 && limit <= 4096
    ensures in_bounds: !result || (x0 >= 0 && x0 < x1 && x1 <= limit)
    ensures accepts: x0 < 0 || x1 <= x0 || x1 > limit || result
{
    return x0 >= 0 && x0 < x1 && x1 <= limit;
}

fn path_clear(p: Path2D&) {
    p.xs.clear();
    p.ys.clear();
    p.starts.clear();
    p.closed.clear();
}

fn path_move_to(p: Path2D&, x: f64, y: f64) -> bool {
    if !is_finite(x) || !is_finite(y) || p.xs.len >= MAX_PATH_VERTS { return false; }
    p.starts.push(p.xs.len);
    p.closed.push(false);
    p.xs.push(x);
    p.ys.push(y);
    return true;
}

fn path_line_to(p: Path2D&, x: f64, y: f64) -> bool {
    if !is_finite(x) || !is_finite(y) || p.xs.len >= MAX_PATH_VERTS { return false; }
    if p.starts.len == 0 { return path_move_to(p, x, y); }
    p.xs.push(x);
    p.ys.push(y);
    return true;
}

fn path_quad_to(p: Path2D&, cx: f64, cy: f64, x: f64, y: f64, steps: i64 = 12) -> bool {
    if p.xs.len == 0 || steps < 1 || steps > 64 { return false; }
    let x0 = p.xs[p.xs.len - 1];
    let y0 = p.ys[p.ys.len - 1];
    for i in 1..steps + 1 {
        let t: f64 = (i as f64) / (steps as f64);
        let mt = 1.0 - t;
        let px = mt * mt * x0 + 2.0 * mt * t * cx + t * t * x;
        let py = mt * mt * y0 + 2.0 * mt * t * cy + t * t * y;
        if !path_line_to(p, px, py) { return false; }
    }
    return true;
}

fn path_cubic_to(p: Path2D&, c1x: f64, c1y: f64, c2x: f64, c2y: f64, x: f64, y: f64, steps: i64 = 16) -> bool {
    if p.xs.len == 0 || steps < 1 || steps > 64 { return false; }
    let x0 = p.xs[p.xs.len - 1];
    let y0 = p.ys[p.ys.len - 1];
    for i in 1..steps + 1 {
        let t: f64 = (i as f64) / (steps as f64);
        let mt = 1.0 - t;
        let mt2 = mt * mt;
        let t2 = t * t;
        let px = mt2 * mt * x0 + 3.0 * mt2 * t * c1x + 3.0 * mt * t2 * c2x + t2 * t * x;
        let py = mt2 * mt * y0 + 3.0 * mt2 * t * c1y + 3.0 * mt * t2 * c2y + t2 * t * y;
        if !path_line_to(p, px, py) { return false; }
    }
    return true;
}

fn path_close(p: Path2D&) {
    if p.closed.len > 0 { p.closed[p.closed.len - 1] = true; }
}

fn path_rect(p: Path2D&, x: f64, y: f64, w: f64, h: f64) -> bool {
    if w <= 0.0 || h <= 0.0 { return false; }
    if !path_move_to(p, x, y) { return false; }
    if !path_line_to(p, x + w, y) { return false; }
    if !path_line_to(p, x + w, y + h) { return false; }
    if !path_line_to(p, x, y + h) { return false; }
    path_close(p);
    return true;
}

fn path_pie_wedge(p: Path2D&, cx: f64, cy: f64, r: f64, start_rad: f64, end_rad: f64, steps: i64 = 32) -> bool {
    if r <= 0.0 || steps < 4 || steps > 128 { return false; }
    if !path_move_to(p, cx, cy) { return false; }
    for i in steps + 1 {
        let ang = start_rad + (end_rad - start_rad) * (i as f64) / (steps as f64);
        if !path_line_to(p, cx + r * cos(ang), cy + r * sin(ang)) { return false; }
    }
    path_close(p);
    return true;
}

fn path_circle(p: Path2D&, cx: f64, cy: f64, r: f64, steps: i64 = 32) -> bool {
    if r <= 0.0 || steps < 6 || steps > 128 { return false; }
    let two_pi: f64 = 6.283185307179586;
    for i in steps {
        let ang = two_pi * (i as f64) / (steps as f64);
        let px = cx + r * cos(ang);
        let py = cy + r * sin(ang);
        if i == 0 {
            if !path_move_to(p, px, py) { return false; }
        } else {
            if !path_line_to(p, px, py) { return false; }
        }
    }
    path_close(p);
    return true;
}

fn path_push_edge(edges: OutlineEdge[>..]&, x0: f64, y0: f64, x1: f64, y1: f64) {
    if y0 == y1 { return; }
    if y0 < y1 {
        edges.push(OutlineEdge { x0: x0, y0: y0, x1: x1, y1: y1, dir: 1 });
    } else {
        edges.push(OutlineEdge { x0: x1, y0: y1, x1: x0, y1: y0, dir: -1 });
    }
}

// Fill arbitrary canvas-sized 2D paths with 4x4 supersampled AA (supports non-zero and even-odd rules).
fn fill_path(c: Canvas&, p: const Path2D&, color: Rgba, rule: i64 = FILL_NONZERO) -> bool {
    if c.width < 1 || c.height < 1 || c.width > 4096 || c.height > 4096 { return false; }
    if p.starts.len == 0 || p.xs.len < 3 { return true; }
    let scale: f64 = c.dpr as f64;
    var edges: OutlineEdge[>..] = [];
    for ci in p.starts.len {
        let s = p.starts[ci];
        let e = if ci + 1 < p.starts.len { p.starts[ci + 1] } else { p.xs.len };
        if e - s < 2 { continue; }
        var k = s;
        while k + 1 < e {
            path_push_edge(edges, p.xs[k] * scale, p.ys[k] * scale, p.xs[k + 1] * scale, p.ys[k + 1] * scale);
            k++;
        }
        path_push_edge(edges, p.xs[e - 1] * scale, p.ys[e - 1] * scale, p.xs[s] * scale, p.ys[s] * scale);
    }
    if edges.len == 0 { return true; }

    var min_x = edges[0].x0;
    var max_x = min_x;
    var min_y = edges[0].y0;
    var max_y = edges[0].y1;
    for ed in edges {
        min_x = min(min_x, min(ed.x0, ed.x1));
        max_x = max(max_x, max(ed.x0, ed.x1));
        min_y = min(min_y, ed.y0);
        max_y = max(max_y, ed.y1);
    }
    let bx0 = max(0, (floor(min_x) as i64) - 1);
    let by0 = max(0, (floor(min_y) as i64) - 1);
    let bx1 = min(c.width, (ceil(max_x) as i64) + 1);
    let by1 = min(c.height, (ceil(max_y) as i64) + 1);
    if !clip_span_valid(bx0, bx1, c.width) || !clip_span_valid(by0, by1, c.height) { return true; }

    let bw = bx1 - bx0;
    var row_cov: i64[>..] = [];
    var xs_hit: f64[>..] = [];
    var ds_hit: i64[>..] = [];
    var py = by0;
    while py < by1 {
        row_cov.clear();
        row_cov.resize(bw, 0);
        for sub_y in 4 {
            let sy: f64 = (py as f64) + ((sub_y as f64) + 0.5) * 0.25;
            xs_hit.clear();
            ds_hit.clear();
            for ed in edges {
                if sy >= ed.y0 && sy < ed.y1 {
                    let t = (sy - ed.y0) / (ed.y1 - ed.y0);
                    xs_hit.push(ed.x0 + t * (ed.x1 - ed.x0));
                    ds_hit.push(ed.dir);
                }
            }
            var i = 1;
            while i < xs_hit.len {
                let kx = xs_hit[i];
                let kd = ds_hit[i];
                var j = i - 1;
                while j >= 0 && xs_hit[j] > kx {
                    xs_hit[j + 1] = xs_hit[j];
                    ds_hit[j + 1] = ds_hit[j];
                    j--;
                }
                xs_hit[j + 1] = kx;
                ds_hit[j + 1] = kd;
                i++;
            }
            if xs_hit.len >= 2 {
                var ci = 0;
                var winding = 0;
                var px_rel = 0;
                while px_rel < bw {
                    let base_x = (bx0 + px_rel) as f64;
                    var hits = 0;
                    for sub_x in 4 {
                        let sx = base_x + ((sub_x as f64) + 0.5) * 0.25;
                        while ci < xs_hit.len && xs_hit[ci] <= sx {
                            winding += ds_hit[ci];
                            ci++;
                        }
                        let inside = if rule == FILL_EVENODD { (winding & 1) != 0 } else { winding != 0 };
                        if inside { hits++; }
                    }
                    if hits > 0 { row_cov[px_rel] += hits; }
                    px_rel++;
                }
            }
        }
        for px_rel in bw {
            let cov = row_cov[px_rel];
            if cov > 0 {
                let alpha = (cov * color.a + 8) / 16;
                set_pixel(c, bx0 + px_rel, py, rgba(color.r, color.g, color.b, alpha));
            }
        }
        py++;
    }
    return true;
}

// Stroke a 2D path with anti-aliased line width (in logical pixels) by expanding segments into quads.
fn stroke_path(c: Canvas&, p: const Path2D&, width_px: f64, color: Rgba) -> bool {
    if width_px <= 0.0 || p.starts.len == 0 { return true; }
    let half = width_px * 0.5;
    var poly = Path2D { .. };
    for ci in p.starts.len {
        let s = p.starts[ci];
        let e = if ci + 1 < p.starts.len { p.starts[ci + 1] } else { p.xs.len };
        let count = e - s;
        if count < 2 { continue; }
        let segs = if p.closed[ci] { count } else { count - 1 };
        for si in segs {
            let i0 = s + si;
            let i1 = s + ((si + 1) % count);
            let x0 = p.xs[i0]; let y0 = p.ys[i0];
            let x1 = p.xs[i1]; let y1 = p.ys[i1];
            let dx = x1 - x0; let dy = y1 - y0;
            let len = sqrt(dx * dx + dy * dy);
            if len < 0.0001 { continue; }
            let nx = -dy * half / len;
            let ny = dx * half / len;
            path_clear(poly);
            path_move_to(poly, x0 + nx, y0 + ny);
            path_line_to(poly, x1 + nx, y1 + ny);
            path_line_to(poly, x1 - nx, y1 - ny);
            path_line_to(poly, x0 - nx, y0 - ny);
            path_close(poly);
            fill_path(c, poly, color, FILL_NONZERO);
        }
    }
    return true;
}

// Smooth horizontal or vertical linear RGBA gradient rectangle fill.
fn fill_rect_gradient(c: Canvas&, lx: i64, ly: i64, lw: i64, lh: i64, start_c: Rgba, end_c: Rgba, vertical: bool) {
    if lw <= 0 || lh <= 0 { return; }
    let d = c.dpr;
    let x = lx * d; let y = ly * d;
    let w = lw * d; let h = lh * d;
    let x0 = max(0, x); let y0 = max(0, y);
    let x1 = min(c.width, x + w); let y1 = min(c.height, y + h);
    if x0 >= x1 || y0 >= y1 { return; }
    let span = max(1, if vertical { h - 1 } else { w - 1 });
    if span > 4096 { return; }
    var py = y0;
    while py < y1 {
        var px = x0;
        while px < x1 {
            let pos = clamp(if vertical { py - y } else { px - x }, 0, span);
            let r = lerp_channel(start_c.r, end_c.r, pos, span);
            let g = lerp_channel(start_c.g, end_c.g, pos, span);
            let b = lerp_channel(start_c.b, end_c.b, pos, span);
            let a = lerp_channel(start_c.a, end_c.a, pos, span);
            set_pixel(c, px, py, rgba(r, g, b, a));
            px++;
        }
        py++;
    }
}
