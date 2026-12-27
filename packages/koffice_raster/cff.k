// CFF 1 INDEX/DICT and Type 2 outlines. Offsets are relative to the bounded
// CFF table slice, including those reached through a CID font's FDArray.
namespace raster;
import std;
import math;
import .canvas;
import .outline_raster;

struct CffIndex {
    count: i64 = 0,
    width: i64 = 0,
    offsets: i64 = 0,
    base: i64 = 0,
    end: i64 = -1,
}

fn cff_offset(b: const u8[:], p: i64, n: i64) -> i64 {
    if p < 0 || n < 1 || n > 4 || p + n > b.len { return -1; }
    var v: i64 = 0;
    for j in n { v = v * 256 + b[p + j]; }
    return v;
}

fn cff_index(b: const u8[:], p: i64) -> CffIndex {
    let count = cff_offset(b, p, 2);
    if count == 0 { return CffIndex { end: p + 2, .. }; }
    if count < 0 || p + 3 > b.len { return CffIndex { .. }; }
    let w: i64 = b[p+2];
    let start = p + 3;
    if cff_offset(b, start, w) != 1 { return CffIndex { .. }; }
    let last = cff_offset(b, start + count * w, w);
    let base = start + (count + 1) * w - 1;
    if last < 1 || base + last > b.len { return CffIndex { .. }; }
    return CffIndex { count: count, width: w, offsets: start, base: base, end: base + last };
}

fn cff_span(b: const u8[:], idx: CffIndex, i: i64) -> i64, i64 {
    if i < 0 || i >= idx.count { return -1, -1; }
    let p = idx.offsets + idx.width * i;
    let a = cff_offset(b, p, idx.width);
    let z = cff_offset(b, p + idx.width, idx.width);
    if a < 1 || z < a || idx.base + z > idx.end { return -1, -1; }
    return idx.base + a, idx.base + z;
}

// The short integer encodings are common to DICT and Type 2.
fn cff_integer(b: const u8[:], p: i64, end: i64, first: i64) -> i64, i64 {
    if first >= 32 && first <= 246 { return first - 139, p; }
    if first >= 247 && first <= 254 && p < end {
        if first < 251 { return (first - 247) * 256 + b[p] + 108, p+1; }
        return -(first - 251) * 256 - b[p] - 108, p+1;
    }
    if first == 28 && p + 2 <= end { return ob_be16s(b, p), p+2; }
    if (first == 29 || first == 255) && p + 4 <= end {
        let n = ob_be32(b, p);
        return if n >= 2147483648 { n - 4294967296 } else { n }, p+4;
    }
    return 0, -1;
}

struct CffDict {
    char_strings: i64 = -1,
    private_offset: i64 = -1,
    private_size: i64 = 0,
    subrs: i64 = -1,
    fd_array: i64 = -1,
    fd_select: i64 = -1,
}

fn cff_dict(b: const u8[:], start: i64, end: i64, d: CffDict&) -> bool {
    if start < 0 || end < start || end > b.len || end - start > 65535 { return false; }
    var p = start;
    var last = 0;
    var prev = 0;
    var count = 0;
    while p < end {
        var op: i64 = b[p]; p++;
        if op == 30 {
            // Real numbers are legal in e.g. FontMatrix, never in an offset.
            while p < end && (b[p] & 15) != 15 && (b[p] >> 4) != 15 { p++; }
            if p >= end { return false; }
            p++;
            prev = last; last = -1; count++;
            continue;
        }
        if op >= 28 {
            let value, next = cff_integer(b, p, end, op);
            if next < 0 || op == 255 { return false; }
            prev = last; last = value; count++; p = next;
            continue;
        }
        if op == 12 {
            if p >= end { return false; }
            op = 1200 + (b[p] as i64); p++;
        }
        if op == 18 {
            if count != 2 || prev < 0 || last < 0 || prev + last > b.len { return false; }
            d.private_size = prev; d.private_offset = last;
        } else if op == 17 || op == 19 || op == 1236 || op == 1237 {
            if count != 1 || last < 0 || last >= b.len { return false; }
            if op == 17 { d.char_strings = last; }
            if op == 19 { d.subrs = last; }
            if op == 1236 { d.fd_array = last; }
            if op == 1237 { d.fd_select = last; }
        }
        count = 0;
    }
    return count == 0;
}

struct CffFont {
    top: CffDict = CffDict { .. },
    glyphs: CffIndex = CffIndex { .. },
    globals: CffIndex = CffIndex { .. },
    fonts: CffIndex = CffIndex { .. },
}

fn cff_font(b: const u8[:], n_glyphs: i64, font: CffFont&) -> bool {
    if b.len < 4 || b[0] != 1 || b[2] < 4 { return false; }
    let names = cff_index(b, b[2]);
    let tops = cff_index(b, names.end);
    if names.count != 1 || tops.count != 1 { return false; }
    let a, z = cff_span(b, tops, 0);
    if !cff_dict(b, a, z, font.top) { return false; }
    let strings = cff_index(b, tops.end);
    font.globals = cff_index(b, strings.end);
    font.glyphs = cff_index(b, font.top.char_strings);
    if font.globals.end < 0 || font.glyphs.count != n_glyphs || n_glyphs == 0 { return false; }
    if font.top.fd_array >= 0 {
        font.fonts = cff_index(b, font.top.fd_array);
        if font.fonts.count == 0 || font.top.fd_select < 0 { return false; }
    }
    return true;
}

fn cff_font_dict_index(b: const u8[:], p: i64, gid: i64) -> i64 {
    if p < 0 || p >= b.len || gid < 0 { return -1; }
    if b[p] == 0 { return cff_offset(b, p+1+gid, 1); }
    if b[p] != 3 { return -1; }
    let ranges = cff_offset(b, p+1, 2);
    if ranges < 1 || p + 5 + 3*ranges > b.len { return -1; }
    var lo = 0;
    var hi = ranges - 1;
    while lo <= hi {
        let mid = (lo + hi) / 2;
        let i = p + 3 + mid * 3;
        if gid < ob_be16(b, i) { hi = mid - 1; }
        else if gid >= ob_be16(b, i + 3) { lo = mid + 1; }
        else { return b[i+2]; }
    }
    return -1;
}

fn cff_local_subrs(b: const u8[:], font: CffFont, gid: i64) -> CffIndex {
    var fd = font.top;
    if font.top.fd_array >= 0 {
        let id = cff_font_dict_index(b, font.top.fd_select, gid);
        let start, end = cff_span(b, font.fonts, id);
        fd = CffDict { .. };
        if !cff_dict(b, start, end, fd) { return CffIndex { .. }; }
    }
    if fd.private_size == 0 { return CffIndex { end: 0, .. }; }
    var priv = CffDict { .. };
    if !cff_dict(b, fd.private_offset, fd.private_offset + fd.private_size, priv) { return CffIndex { .. }; }
    if priv.subrs < 0 { return CffIndex { end: 0, .. }; }
    return cff_index(b, fd.private_offset + priv.subrs);
}

// Coordinates in CharStrings are relative, with positive Y upwards. Convert
// once at each segment so the TT and CFF paths share a scan converter.
struct Type2Pen {
    x: f64 = 0.0,
    y: f64 = 0.0,
    scale: f64 = 1.0,
    start_x: f64 = 0.0,
    start_y: f64 = 0.0,
    open: bool = false,
}

fn cff_close(edges: OutlineEdge[>..]&, pen: Type2Pen&) {
    if pen.open { push_edge(edges, pen.x, pen.y, pen.start_x, pen.start_y); }
    pen.open = false;
}

fn cff_line(edges: OutlineEdge[>..]&, pen: Type2Pen&, dx: f64, dy: f64) {
    let x = pen.x + dx * pen.scale;
    let y = pen.y - dy * pen.scale;
    push_edge(edges, pen.x, pen.y, x, y);
    pen.x = x; pen.y = y;
}

fn cff_curve(edges: OutlineEdge[>..]&, pen: Type2Pen&,
             dx1: f64, dy1: f64, dx2: f64, dy2: f64, dx3: f64, dy3: f64) {
    let x0 = pen.x; let y0 = pen.y;
    let x1 = x0 + pen.scale * dx1; let y1 = y0 - pen.scale * dy1;
    let x2 = x1 + pen.scale * dx2; let y2 = y1 - pen.scale * dy2;
    let x3 = x2 + pen.scale * dx3; let y3 = y2 - pen.scale * dy3;
    for i in 8 {
        let t = (i + 1) * 0.125;
        let s = 1.0 - t;
        let x = s*s*s*x0 + 3.0*s*s*t*x1 + 3.0*s*t*t*x2 + t*t*t*x3;
        let y = s*s*s*y0 + 3.0*s*s*t*y1 + 3.0*s*t*t*y2 + t*t*t*y3;
        push_edge(edges, pen.x, pen.y, x, y);
        pen.x = x; pen.y = y;
    }
}

// Type 2 path operators. All operand counts are checked before consuming.
fn cff_path(edges: OutlineEdge[>..]&, pen: Type2Pen&, op: i64, a: const f64[:]) -> bool {
    let n = a.len;
    if !pen.open || n == 0 { return false; }
    var i = 0;
    if op == 5 || op == 25 { // rlineto / rlinecurve
        let count = if op == 25 { n - 6 } else { n };
        if count < 2 || count % 2 != 0 { return false; }
        while i < count {
            cff_line(edges, pen, a[i], a[i+1]);
            i += 2;
        }
        if op == 25 { cff_curve(edges, pen, a[i], a[i+1], a[i+2], a[i+3], a[i+4], a[i+5]); }
    } else if op == 6 || op == 7 { // hlineto / vlineto
        var horizontal = op == 6;
        for v in a {
            if horizontal { cff_line(edges, pen, v, 0.0); }
            else { cff_line(edges, pen, 0.0, v); }
            horizontal = !horizontal;
        }
    } else if op == 8 || op == 24 { // rrcurveto / rcurveline
        let count = if op == 24 { n - 2 } else { n };
        if count < 6 || count % 6 != 0 { return false; }
        while i < count {
            cff_curve(edges, pen, a[i], a[i+1], a[i+2], a[i+3], a[i+4], a[i+5]);
            i += 6;
        }
        if op == 24 { cff_line(edges, pen, a[i], a[i+1]); }
    } else if op == 26 || op == 27 { // vvcurveto / hhcurveto
        if n < 4 || n % 4 > 1 { return false; }
        var first = 0.0;
        if n % 4 == 1 { first = a[0]; i++; }
        while i < n {
            if op == 26 { cff_curve(edges, pen, first, a[i], a[i+1], a[i+2], 0.0, a[i+3]); }
            else { cff_curve(edges, pen, a[i], first, a[i+1], a[i+2], a[i+3], 0.0); }
            i += 4; first = 0.0;
        }
    } else if op == 30 || op == 31 { // vhcurveto / hvcurveto
        if n < 4 || n % 4 > 1 { return false; }
        var horizontal = op == 31;
        while i + 4 <= n {
            let last = if i + 5 == n { a[i+4] } else { 0.0 };
            if horizontal { cff_curve(edges, pen, a[i], 0.0, a[i+1], a[i+2], last, a[i+3]); }
            else { cff_curve(edges, pen, 0.0, a[i], a[i+1], a[i+2], a[i+3], last); }
            horizontal = !horizontal;
            i += 4;
        }
    } else if op == 1234 && n == 7 { // hflex
        cff_curve(edges, pen, a[0], 0.0, a[1], a[2], a[3], 0.0);
        cff_curve(edges, pen, a[4], 0.0, a[5], -a[2], a[6], 0.0);
    } else if op == 1235 && n == 13 { // flex
        cff_curve(edges, pen, a[0], a[1], a[2], a[3], a[4], a[5]);
        cff_curve(edges, pen, a[6], a[7], a[8], a[9], a[10], a[11]);
    } else if op == 1236 && n == 9 { // hflex1
        cff_curve(edges, pen, a[0], a[1], a[2], a[3], a[4], 0.0);
        cff_curve(edges, pen, a[5], 0.0, a[6], a[7], a[8], -(a[1]+a[3]+a[7]));
    } else if op == 1237 && n == 11 { // flex1
        let dx = a[0] + a[2] + a[4] + a[6] + a[8];
        let dy = a[1] + a[3] + a[5] + a[7] + a[9];
        cff_curve(edges, pen, a[0], a[1], a[2], a[3], a[4], a[5]);
        if dx*dx > dy*dy { cff_curve(edges, pen, a[6], a[7], a[8], a[9], a[10], -dy); }
        else { cff_curve(edges, pen, a[6], a[7], a[8], a[9], -dx, a[10]); }
    } else { return false; }
    return true;
}

// Type 2 uses one operand stack across calls. Keep the call stack explicit
// and bound both the amount of work and the resulting outline size.
fn decode_cff_edges(b: const u8[:], font: CffFont, gid: i64,
                    origin: f64, baseline: f64, scale: f64, edges: OutlineEdge[>..]&) -> bool {
    let start, stop = cff_span(b, font.glyphs, gid);
    if start < 0 || stop > b.len { return false; }
    let locals = cff_local_subrs(b, font, gid);
    if locals.end < 0 { return false; }
    var pen = Type2Pen { x: origin, y: baseline, scale: scale, .. };
    var p = start;
    var end = stop;
    var returns: i64[..10] = [];
    var limits: i64[..10] = [];
    var args: f64[..48] = [];
    var hints = 0;
    var have_width = false;
    var budget = 65536;
    while p < end && budget > 0 && edges.len <= 16384 {
        budget--;
        var op: i64 = b[p]; p++;
        if op == 28 || op >= 32 {
            let value, next = cff_integer(b, p, end, op);
            if next < 0 || args.len >= 48 { return false; }
            args.push(if op == 255 { value / 65536.0 } else { value as f64 });
            p = next;
            continue;
        }
        if op == 10 || op == 29 { // callsubr / callgsubr
            if args.len == 0 || returns.len >= 10 { return false; }
            let idx = if op == 10 { locals } else { font.globals };
            let bias = if idx.count < 1240 { 107 } else if idx.count < 33900 { 1131 } else { 32768 };
            let sub = args.pop();
            let a, z = cff_span(b, idx, (sub as i64) + bias);
            if a < 0 || z > b.len { return false; }
            returns.push(p); limits.push(end);
            p = a; end = z;
            continue;
        }
        if op == 11 {
            if returns.len == 0 { return false; }
            p = returns.pop(); end = limits.pop();
            continue;
        }
        if op == 12 {
            if p >= end { return false; }
            op = 1200 + (b[p] as i64); p++;
        }
        let n = args.len;
        if op == 1 || op == 3 || op == 18 || op == 23 || op == 19 || op == 20 {
            if have_width && n % 2 != 0 { return false; }
            hints += n / 2;
            if hints > 96 { return false; }
            if op == 19 || op == 20 {
                p += (hints + 7) / 8;
                if p > end { return false; }
            }
        } else if op == 4 || op == 21 || op == 22 {
            let required = if op == 21 { 2 } else { 1 };
            if n != required && (have_width || n != required + 1) { return false; }
            cff_close(edges, pen);
            if op != 4 { pen.x += args[n-required] * scale; }
            if op != 22 { pen.y -= args[n-1] * scale; }
            pen.start_x = pen.x; pen.start_y = pen.y; pen.open = true;
        } else if op == 14 {
            if n > 0 && (have_width || n != 1) { return false; }
            cff_close(edges, pen);
            return true;
        } else if !cff_path(edges, pen, op, args[..]) { return false; }
        have_width = true;
        args.clear();
    }
    return false;
}
