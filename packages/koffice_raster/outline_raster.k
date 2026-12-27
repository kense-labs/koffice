// Pure-K TrueType (`glyf`/`loca`) Quadratic Bezier Vector Outline Decoder,
// 4x4 Supersampled Non-Zero Winding Anti-Aliased Scanline Rasterizer, and BiDi RTL Helper.
// Layer 0 Pure (zero host I/O, deterministic bit-identical AA across platforms).
namespace raster;
import std;
import math;
import koffice_policy;
import .canvas;

struct OutlineEdge {
    x0: f64 = 0.0,
    y0: f64 = 0.0,
    x1: f64 = 0.0,
    y1: f64 = 0.0,
    dir: i64 = 1, // +1 downward, -1 upward
}

fn ob_be16(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 2 > b.len { return 0; }
    let hi: i64 = b[off];
    let lo: i64 = b[off + 1];
    return (hi << 8) | lo;
}

fn ob_be16s(b: const u8[:], off: i64) -> i64 {
    let v = ob_be16(b, off);
    return if v >= 32768 { v - 65536 } else { v };
}

fn ob_be32(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 4 > b.len { return 0; }
    let b0: i64 = b[off];
    let b1: i64 = b[off + 1];
    let b2: i64 = b[off + 2];
    let b3: i64 = b[off + 3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

// Lookup glyph byte range (offset, length) in `glyf` table via `loca`.
fn ttf_glyph_range(f: TtfFace, data: const u8[:], gid: i64) -> i64, i64 {
    if !f.valid || f.loca_off < 0 || f.glyf_off < 0 || gid < 0 || gid >= f.num_glyphs {
        return -1, 0;
    }
    var off0: i64 = 0;
    var off1: i64 = 0;
    if f.index_to_loc_fmt == 0 {
        let p = f.loca_off + gid * 2;
        if p + 4 > data.len { return -1, 0; }
        off0 = ob_be16(data, p) * 2;
        off1 = ob_be16(data, p + 2) * 2;
    } else {
        let p = f.loca_off + gid * 4;
        if p + 8 > data.len { return -1, 0; }
        off0 = ob_be32(data, p);
        off1 = ob_be32(data, p + 4);
    }
    if off0 < 0 || off1 < off0 || f.glyf_off + off1 > data.len { return -1, 0; }
    return f.glyf_off + off0, off1 - off0;
}

fn push_edge(edges: OutlineEdge[>..]&, ax: f64, ay: f64, bx: f64, by: f64) {
    let dy = by - ay;
    if dy > -0.0001 && dy < 0.0001 { return; }
    if ay < by {
        edges.push(OutlineEdge { x0: ax, y0: ay, x1: bx, y1: by, dir: 1 });
    } else {
        edges.push(OutlineEdge { x0: bx, y0: by, x1: ax, y1: ay, dir: -1 });
    }
}

// Flatten a quadratic Bezier curve (p0 -> ctrl -> p2) into 6 straight segments.
fn push_quad_bezier(edges: OutlineEdge[>..]&, x0: f64, y0: f64, cx: f64, cy: f64, x2: f64, y2: f64) {
    var px = x0;
    var py = y0;
    let steps = 6;
    for s in steps {
        let t: f64 = ((s + 1) as f64) / steps;
        let mt = 1.0 - t;
        let nx = mt * mt * x0 + 2.0 * mt * t * cx + t * t * x2;
        let ny = mt * mt * y0 + 2.0 * mt * t * cy + t * t * y2;
        push_edge(edges, px, py, nx, ny);
        px = nx;
        py = ny;
    }
}

// Decode a simple TrueType glyph contour set into pixel-space OutlineEdges.
fn decode_simple_glyf_edges(
    data: const u8[:],
    goff: i64,
    glen: i64,
    origin_x: f64,
    baseline_y: f64,
    scale: f64,
    edges: OutlineEdge[>..]&
) -> bool {
    if glen < 10 || goff + glen > data.len { return false; }
    let n_contours = ob_be16s(data, goff);
    if n_contours <= 0 { return false; }
    if !policy::glyf_contour_bounds_ok(n_contours, 0) { return false; }

    let end_pts_off = goff + 10;
    if end_pts_off + n_contours * 2 + 2 > goff + glen { return false; }
    var end_pts: i64[>..] = [];
    for ci in n_contours {
        end_pts.push(ob_be16(data, end_pts_off + ci * 2));
    }
    let n_points = end_pts[n_contours - 1] + 1;
    if !policy::glyf_contour_bounds_ok(n_contours, n_points) || n_points <= 0 { return false; }

    let instr_len = ob_be16(data, end_pts_off + n_contours * 2);
    var pos = end_pts_off + n_contours * 2 + 2 + instr_len;
    if pos > goff + glen { return false; }

    var flags: u8[>..] = [];
    while flags.len < n_points && pos < goff + glen {
        let fl = data[pos];
        pos++;
        flags.push(fl);
        if (fl & 0x08) != 0 && pos < goff + glen {
            let rep: i64 = data[pos];
            pos++;
            for _ in rep {
                if flags.len < n_points { flags.push(fl); }
            }
        }
    }
    if flags.len != n_points { return false; }

    var xs: i64[>..] = [];
    var cur_x: i64 = 0;
    for i in n_points {
        let fl: i64 = flags[i];
        if (fl & 0x02) != 0 {
            if pos >= goff + glen { return false; }
            let dx: i64 = data[pos]; pos++;
            cur_x += if (fl & 0x10) != 0 { dx } else { -dx };
        } else if (fl & 0x10) == 0 {
            if pos + 2 > goff + glen { return false; }
            cur_x += ob_be16s(data, pos); pos += 2;
        }
        xs.push(cur_x);
    }

    var ys: i64[>..] = [];
    var cur_y: i64 = 0;
    for i in n_points {
        let fl: i64 = flags[i];
        if (fl & 0x04) != 0 {
            if pos >= goff + glen { return false; }
            let dy: i64 = data[pos]; pos++;
            cur_y += if (fl & 0x20) != 0 { dy } else { -dy };
        } else if (fl & 0x20) == 0 {
            if pos + 2 > goff + glen { return false; }
            cur_y += ob_be16s(data, pos); pos += 2;
        }
        ys.push(cur_y);
    }

    var start_idx = 0;
    for ci in n_contours {
        let end_idx = end_pts[ci];
        let count = end_idx - start_idx + 1;
        if count >= 2 && end_idx < n_points {
            let f0_on = (flags[start_idx] & 0x01) != 0;
            let flast_on = (flags[end_idx] & 0x01) != 0;
            var sx: f64 = 0.0;
            var sy: f64 = 0.0;
            var first_i = 0;
            if f0_on {
                sx = origin_x + xs[start_idx] * scale;
                sy = baseline_y - ys[start_idx] * scale;
                first_i = 1;
            } else if flast_on {
                sx = origin_x + xs[end_idx] * scale;
                sy = baseline_y - ys[end_idx] * scale;
                first_i = 0;
            } else {
                let mx = ((xs[start_idx] + xs[end_idx]) as f64) * 0.5;
                let my = ((ys[start_idx] + ys[end_idx]) as f64) * 0.5;
                sx = origin_x + mx * scale;
                sy = baseline_y - my * scale;
                first_i = 0;
            }
            var cx = sx;
            var cy = sy;
            var has_ctrl = false;
            var ctrl_x = 0.0;
            var ctrl_y = 0.0;

            var k = first_i;
            while k < count {
                let pi = start_idx + k;
                let px = origin_x + xs[pi] * scale;
                let py = baseline_y - ys[pi] * scale;
                let on_c = (flags[pi] & 0x01) != 0;
                if on_c {
                    if has_ctrl {
                        push_quad_bezier(edges, cx, cy, ctrl_x, ctrl_y, px, py);
                        has_ctrl = false;
                    } else {
                        push_edge(edges, cx, cy, px, py);
                    }
                    cx = px; cy = py;
                } else {
                    if has_ctrl {
                        let mid_x = (ctrl_x + px) * 0.5;
                        let mid_y = (ctrl_y + py) * 0.5;
                        push_quad_bezier(edges, cx, cy, ctrl_x, ctrl_y, mid_x, mid_y);
                        cx = mid_x; cy = mid_y;
                        ctrl_x = px; ctrl_y = py;
                    } else {
                        ctrl_x = px; ctrl_y = py;
                        has_ctrl = true;
                    }
                }
                k++;
            }
            if has_ctrl {
                push_quad_bezier(edges, cx, cy, ctrl_x, ctrl_y, sx, sy);
            } else {
                push_edge(edges, cx, cy, sx, sy);
            }
        }
        start_idx = end_idx + 1;
    }
    return edges.len > 0;
}

// Decode without borrowing the pixel buffer. The scan converter also accepts
// cubic CFF outlines after flattening.
fn decode_ttf_edges(f: TtfFace, data: const u8[:], gid: i64, origin_x: f64,
                    baseline_y: f64, scale: f64, edges: OutlineEdge[>..]&) -> bool {
    var ok_decode = false;

    let goff, glen = ttf_glyph_range(f, data, gid);
    if goff >= 0 {
        if glen == 0 {
            ok_decode = true;
        } else if glen >= 10 && goff + glen <= data.len {
            let n_contours = ob_be16s(data, goff);
            if n_contours > 0 {
                ok_decode = decode_simple_glyf_edges(data, goff, glen, origin_x, baseline_y, scale, edges);
            } else if n_contours < 0 {
                var p = goff + 10;
                var comps = 0;
                while p + 4 <= goff + glen && comps < 4 {
                    let cflags = ob_be16(data, p);
                    let cgid = ob_be16(data, p + 2);
                    p += 4;
                    var dx: i64 = 0;
                    var dy: i64 = 0;
                    if (cflags & 0x0001) != 0 {
                        if p + 4 > goff + glen { break; }
                        dx = ob_be16s(data, p); dy = ob_be16s(data, p + 2); p += 4;
                    } else {
                        if p + 2 > goff + glen { break; }
                        let b0: i64 = data[p]; let b1: i64 = data[p + 1]; p += 2;
                        dx = if b0 >= 128 { b0 - 256 } else { b0 };
                        dy = if b1 >= 128 { b1 - 256 } else { b1 };
                    }
                    if (cflags & 0x0008) != 0 { p += 2; }
                    else if (cflags & 0x0040) != 0 { p += 4; }
                    else if (cflags & 0x0080) != 0 { p += 8; }
                    let sub_off, sub_len = ttf_glyph_range(f, data, cgid);
                    if sub_off >= 0 && sub_len >= 10 {
                        let _ = decode_simple_glyf_edges(
                            data, sub_off, sub_len,
                            origin_x + dx * scale,
                            baseline_y - dy * scale,
                            scale, edges
                        );
                    }
                    comps++;
                    if (cflags & 0x0020) == 0 { break; }
                }
                ok_decode = edges.len > 0;
            } else {
                ok_decode = true;
            }
        }
    }
    return ok_decode;
}

// Canvas dimensions are capped at 4096 physical pixels. Keep the scan
// window bounded before allocating coverage rows or subtracting endpoints.
fn outline_span_ok(first: i64, end: i64) -> bool
    ensures in_canvas: !result || (first >= 0 && first < end && end <= 4096)
    ensures bounded: !result || (end-first >= 1 && end-first <= 256)
    ensures accepts_visible: first < 0 || end > 4096 || end <= first || end-first > 256 || result
{
    return first >= 0 && end <= 4096 && end > first && end-first <= 256;
}

// Keep the one-pixel lower and two-pixel upper padding even for offscreen
// glyphs. Only the scan bounds are quantized, never the sampled edges.
fn outline_pixel(value: f64) -> i64 {
    return trunc(clamp(value,-2.0,4097.0)) as i64;
}

fn paint_outline(c: Canvas&, edges: const OutlineEdge[:], color: Rgba,
                 clip_x0: i64, clip_y0: i64, clip_x1: i64, clip_y1: i64) -> bool {
    if edges.len == 0 { return true; }
    var min_x = edges[0].x0;
    var min_y = edges[0].y0;
    var max_x = min_x;
    var max_y = min_y;
    for e in edges {
        if !is_finite(e.x0) || !is_finite(e.x1) ||
           !is_finite(e.y0) || !is_finite(e.y1) { return false; }
        min_x = min(min_x, min(e.x0, e.x1));
        max_x = max(max_x, max(e.x0, e.x1));
        min_y = min(min_y, e.y0);
        max_y = max(max_y, e.y1);
    }

    let bx0 = max(max(0, clip_x0), outline_pixel(min_x) - 1);
    let by0 = max(max(0, clip_y0), outline_pixel(min_y) - 1);
    let bx1 = min(min(c.width, clip_x1), outline_pixel(max_x) + 2);
    let by1 = min(min(c.height, clip_y1), outline_pixel(max_y) + 2);
    if !outline_span_ok(bx0,bx1) || !outline_span_ok(by0,by1) { return true; }

    let bw = bx1 - bx0;

    var row_cov: i64[>..] = [];
    var xs_hit: f64[>..] = [];
    var ds_hit: i64[>..] = [];
    var py = by0;
    while py < by1 {
        row_cov.clear();
        row_cov.resize(bw, 0);
        for sub_y in 4 {
            let sy: f64 = py + (sub_y + 0.5) * 0.25;
            xs_hit.clear();
            ds_hit.clear();
            for e in edges {
                if sy >= e.y0 && sy < e.y1 {
                    let t = (sy - e.y0) / (e.y1 - e.y0);
                    let ix = e.x0 + t * (e.x1 - e.x0);
                    xs_hit.push(ix);
                    ds_hit.push(e.dir);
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
                        let sx: f64 = base_x + (sub_x + 0.5) * 0.25;
                        while ci < xs_hit.len && xs_hit[ci] <= sx {
                            winding += ds_hit[ci];
                            ci++;
                        }
                        if winding != 0 { hits++; }
                    }
                    if hits > 0 { row_cov[px_rel] += hits; }
                    px_rel++;
                }
            }
        }
        var px_rel = 0;
        while px_rel < bw {
            let cov = row_cov[px_rel];
            if cov > 0 {
                let alpha = (cov * color.a + 8) / 16;
                if policy::alpha_blend_byte_ok(alpha) {
                    set_pixel(c, bx0 + px_rel, py, rgba(color.r, color.g, color.b, alpha));
                }
            }
            px_rel++;
        }
        py++;
    }
    return true;
}

// Count pixels in a region that are neither pure background nor pure foreground (proves genuine AA!).
fn count_antialiased_pixels(c: const Canvas&, x: i64, y: i64, w: i64, h: i64, bg: Rgba, fg: Rgba) -> i64 {
    let x0 = max(0, x);
    let y0 = max(0, y);
    let x1 = min(c.width, x + w);
    let y1 = min(c.height, y + h);
    var cnt = 0;
    var row = y0;
    while row < y1 {
        var col = x0;
        while col < x1 {
            let px = get_pixel(c, col, row);
            let is_bg = px.r == bg.r && px.g == bg.g && px.b == bg.b;
            let is_fg = px.r == fg.r && px.g == fg.g && px.b == fg.b;
            if !is_bg && !is_fg { cnt++; }
            col++;
        }
        row++;
    }
    return cnt;
}

// Unicode BiDi RTL codepoint detector (Arabic U+0600..U+06FF, Hebrew U+0590..U+05FF).
fn is_rtl_codepoint(cp: i64) -> bool {
    return (cp >= 0x0590 && cp <= 0x05FF) || (cp >= 0x0600 && cp <= 0x06FF) || (cp >= 0xFB50 && cp <= 0xFDFF);
}

// Visual right-to-left reordering for a pure RTL run.
fn rtl_reorder_run(src: const u8[:], out: u8[>..]&) {
    out.clear();
    var starts: i64[>..] = [];
    var ends: i64[>..] = [];
    var i = 0;
    while i < src.len {
        let b = src[i];
        let step = if b < 0x80 { 1 } else if (b & 0xE0) == 0xC0 { 2 } else if (b & 0xF0) == 0xE0 { 3 } else { 4 };
        let e = min(src.len, i + step);
        starts.push(i);
        ends.push(e);
        i = e;
    }
    var k = starts.len - 1;
    while k >= 0 {
        out.append(src[starts[k]..ends[k]]);
        k--;
    }
}
