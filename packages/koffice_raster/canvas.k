// Deterministic RGBA software rasterizer & PNG encoder for KOffice.
// Pure K, zero host I/O: produces bit-identical PNGs across platforms.
namespace raster;
import std;
import math;
import compress.gzip;
import hash;

struct Rgba {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,
}

fn rgb(r: i64, g: i64, b: i64) -> Rgba {
    return Rgba {
        r: clamp_u8(r),
        g: clamp_u8(g),
        b: clamp_u8(b),
        a: 255,
    };
}

fn rgba(r: i64, g: i64, b: i64, a: i64) -> Rgba {
    return Rgba {
        r: clamp_u8(r),
        g: clamp_u8(g),
        b: clamp_u8(b),
        a: clamp_u8(a),
    };
}

fn hex(code: i64) -> Rgba {
    return rgb((code >> 16) & 255, (code >> 8) & 255, code & 255);
}

fn clamp_u8(v: i64) -> u8 {
    if v <= 0 { return 0; }
    if v >= 255 { return 255; }
    return v as! u8;
}

// Parsed TrueType/OpenType SFNT font metadata & table offsets (stored on Canvas for AA vector text).
struct TtfFace {
    valid: bool = false,
    is_otf: bool = false,
    units_per_em: i64 = 1000,
    ascent: i64 = 800,
    descent: i64 = -200,
    num_glyphs: i64 = 0,
    num_hmetrics: i64 = 0,
    index_to_loc_fmt: i64 = 0,
    cmap_off: i64 = -1,
    hmtx_off: i64 = -1,
    head_off: i64 = -1,
    hhea_off: i64 = -1,
    maxp_off: i64 = -1,
    loca_off: i64 = -1,
    glyf_off: i64 = -1,
    cff_off: i64 = -1,
    cff_len: i64 = 0,
    kern_off: i64 = -1,
    kern_len: i64 = 0,
    gpos_off: i64 = -1,
    gpos_len: i64 = 0,
    cmap4_off: i64 = -1,
    cmap12_off: i64 = -1,
    ascii_ready: bool = false,
    ascii_gid: i64[128] = [0; 128],
    ascii_adv_u: i64[128] = [0; 128],
}

struct FontRange {
    emoji_subtable: i64 = 0,
    emoji_end: i64 = 0,
    face: TtfFace = TtfFace { .. },
    start: i64 = 0,
    end: i64 = 0,
}

// PNG scanline buffer: each row is (1 filter byte + width * 4 RGBA bytes).
// Concatenate font bytes, keeping each offset table local to its own slice.
// width/height and storage use physical pixels. Widget coordinates are logical.
root struct Canvas {
    dpr: i64 = 1,
    width: i64 = 0,
    height: i64 = 0,
    stride: i64 = 0,
    pixels: u8[>..] = [],
    fonts: FontRange[>..] = [],
    font_bytes: u8[>..] = [],
}

fn init(c: Canvas&, logical_w: i64, logical_h: i64, bg: Rgba) -> bool {
    c.pixels.clear();
    if (c.dpr != 1 && c.dpr != 2) || logical_w < 1 || logical_h < 1 ||
       logical_w > 4096 / c.dpr || logical_h > 4096 / c.dpr {
        c.width = 0;
        c.height = 0;
        c.stride = 0;
        return false;
    }
    let width = logical_w * c.dpr;
    let height = logical_h * c.dpr;
    c.width = width;
    c.height = height;
    c.stride = 1 + width * 4;
    c.pixels.resize(height * c.stride, 0);
    for y in height {
        let row_base = y * c.stride;
        c.pixels[row_base] = 0; // PNG filter type None
        for x in width {
            let p = row_base + 1 + x * 4;
            c.pixels[p] = bg.r;
            c.pixels[p + 1] = bg.g;
            c.pixels[p + 2] = bg.b;
            c.pixels[p + 3] = bg.a;
        }
    }
    return true;
}

fn set_pixel(c: Canvas&, x: i64, y: i64, color: Rgba) {
    if x < 0 || y < 0 || x >= c.width || y >= c.height { return; }
    let p = y * c.stride + 1 + x * 4;
    if color.a == 255 {
        c.pixels[p] = color.r;
        c.pixels[p + 1] = color.g;
        c.pixels[p + 2] = color.b;
        c.pixels[p + 3] = 255;
        return;
    }
    if color.a == 0 { return; }
    let a: i64 = color.a;
    let inv: i64 = 255 - a;
    c.pixels[p] = ((color.r * a + c.pixels[p] * inv) / 255) as! u8;
    c.pixels[p + 1] = ((color.g * a + c.pixels[p + 1] * inv) / 255) as! u8;
    c.pixels[p + 2] = ((color.b * a + c.pixels[p + 2] * inv) / 255) as! u8;
    c.pixels[p + 3] = 255;
}

fn get_pixel(c: const Canvas&, x: i64, y: i64) -> Rgba {
    if x < 0 || y < 0 || x >= c.width || y >= c.height { return rgba(0, 0, 0, 0); }
    let p = y * c.stride + 1 + x * 4;
    return Rgba { r: c.pixels[p], g: c.pixels[p + 1], b: c.pixels[p + 2], a: c.pixels[p + 3] };
}

fn fill_rect(c: Canvas&, x: i64, y: i64, w: i64, h: i64, color: Rgba) {
    let d = c.dpr;
    fill_device_rect(c, x*d, y*d, w*d, h*d, color);
}

fn fill_device_rect(c: Canvas&, x: i64, y: i64, w: i64, h: i64, color: Rgba) {
    if w <= 0 || h <= 0 { return; }
    let x0 = max(0, x);
    let y0 = max(0, y);
    let x1 = min(c.width, x + w);
    let y1 = min(c.height, y + h);
    if x0 >= x1 || y0 >= y1 { return; }
    var row = y0;
    while row < y1 {
        var col = x0;
        while col < x1 {
            set_pixel(c, col, row, color);
            col++;
        }
        row++;
    }
}

// Blend a pixel once, including the caller's opacity. Distances are measured
// from device pixel centres; a boundary through the centre covers half a pixel.
fn paint_edge(c: Canvas&, x: i64, y: i64, color: Rgba, coverage: f64) {
    if coverage <= 0.0 { return; }
    if coverage >= 1.0 { set_pixel(c,x,y,color); return; }
    var ink = color;
    ink.a = trunc(coverage * color.a + 0.5) as u8;
    set_pixel(c,x,y,ink);
}

fn fill_rounded_rect(c: Canvas&, lx: i64, ly: i64, lw: i64, lh: i64, lr: i64, color: Rgba) {
    let d = c.dpr;
    let x = lx * d;
    let y = ly * d;
    let w = lw * d;
    let h = lh * d;
    if w <= 0 || h <= 0 { return; }
    let r = min(lr*d, min(w/2,h/2));
    if r <= 0 { fill_device_rect(c,x,y,w,h,color); return; }
    let x0 = max(0,x);
    let x1 = min(c.width,x+w);
    if x0 >= x1 { return; }
    // Use doubled coordinates to keep both sides symmetric. Only the
    // one-pixel transition band needs a square root.
    let inner = (2*r-1)*(2*r-1);
    let outer = (2*r+1)*(2*r+1);
    var py = max(0,y);
    while py < min(c.height,y+h) {
        let dy = max(0,abs(2*(py-y)+1-h) - (h-2*r));
        if dy == 0 {
            fill_device_rect(c,x0,py,x1-x0,1,color);
        } else {
            var px = x0;
            while px < x1 {
                let dx = max(0,abs(2*(px-x)+1-w) - (w-2*r));
                let dist = dx*dx + dy*dy;
                if dist <= inner { set_pixel(c,px,py,color); }
                else if dist < outer {
                    paint_edge(c,px,py,color,0.5*((2*r+1) as f64 - sqrt(dist as f64)));
                }
                px++;
            }
        }
        py++;
    }
}

// A hollow, background-independent ring for toolbar glyphs.
fn draw_ring(c: Canvas&, x: i64, y: i64, size: i64, color: Rgba, half: i64 = 0) {
    // Negative selects the left semicircle, positive the right.
    let d = c.dpr;
    let n = size*d;
    let radius = (n-d) as f64 * 0.5;
    for j in n {
        let dy = (2*j+1-n) as f64 * 0.5;
        for i in n {
            if (half < 0 && i >= n/2) || (half > 0 && i < n/2) { continue; }
            let dx = (2*i+1-n) as f64 * 0.5;
            let distance = sqrt(dx*dx+dy*dy)-radius;
            paint_edge(c,x*d+i,y*d+j,color,0.5*(d+1)-abs(distance));
        }
    }
}

fn stroke_rect(c: Canvas&, x: i64, y: i64, w: i64, h: i64, thickness: i64, color: Rgba) {
    if w <= 0 || h <= 0 || thickness <= 0 { return; }
    fill_rect(c, x, y, w, thickness, color);
    fill_rect(c, x, y + h - thickness, w, thickness, color);
    fill_rect(c, x, y, thickness, h, color);
    fill_rect(c, x + w - thickness, y, thickness, h, color);
}

// WPS-style double-line rectangular border (page borders, financial table totals).
fn stroke_double_rect(c: Canvas&, x: i64, y: i64, w: i64, h: i64, gap: i64, color: Rgba) {
    let g = max(2, gap);
    stroke_rect(c, x, y, w, h, 1, color);
    if w > g * 2 + 2 && h > g * 2 + 2 {
        stroke_rect(c, x + g, y + g, w - g * 2, h - g * 2, 1, color);
    }
}

// Analytic anti-aliased hollow rounded border (symmetric at 1x and 2x DPR, zero overdraw).
fn stroke_rounded_rect(c: Canvas&, lx: i64, ly: i64, lw: i64, lh: i64, lr: i64, thickness: i64, color: Rgba) {
    let d = c.dpr;
    let x = lx * d;
    let y = ly * d;
    let w = lw * d;
    let h = lh * d;
    let t = thickness * d;
    if w <= 0 || h <= 0 || t <= 0 { return; }
    let r = min(lr * d, min(w / 2, h / 2));
    if r <= 0 { stroke_rect(c, lx, ly, lw, lh, thickness, color); return; }
    if t * 2 >= w || t * 2 >= h { fill_rounded_rect(c, lx, ly, lw, lh, lr, color); return; }
    let x0 = max(0, x);
    let x1 = min(c.width, x + w);
    let y0 = max(0, y);
    let y1 = min(c.height, y + h);
    if x0 >= x1 || y0 >= y1 { return; }
    let r_out: f64 = r as f64;
    let r_in: f64 = max(0.0, (r - t) as f64);
    let hw: f64 = (w as f64) * 0.5 - r_out;
    let hh: f64 = (h as f64) * 0.5 - r_out;
    let cx: f64 = (x as f64) + (w as f64) * 0.5;
    let cy: f64 = (y as f64) + (h as f64) * 0.5;
    let t_f: f64 = t as f64;
    var py = y0;
    while py < y1 {
        let dy_c = abs(((py as f64) + 0.5) - cy);
        let qy = dy_c - hh;
        var px = x0;
        while px < x1 {
            let dx_c = abs(((px as f64) + 0.5) - cx);
            let qx = dx_c - hw;
            var sd: f64 = 0.0;
            if qx > 0.0 && qy > 0.0 {
                sd = sqrt(qx * qx + qy * qy) - r_out;
            } else {
                sd = max(qx, qy) - r_out;
            }
            // Coverage is 1 inside the ring [-t_f, 0], with 1px AA transitions on both edges.
            let cov_out = clamp(0.5 - sd, 0.0, 1.0);
            let cov_in = clamp(sd + t_f + 0.5, 0.0, 1.0);
            let cov = min(cov_out, cov_in);
            if cov > 0.0 {
                paint_edge(c, px, py, color, cov);
            }
            px++;
        }
        py++;
    }
}

// Provably bounded 96-DPI continuous typography scaling (pt -> logical px at zoom_pct).
fn pt_to_px_zoomed(pt: i64, zoom_pct: i64) -> i64
    requires valid: pt >= 1 && pt <= 144 && zoom_pct >= 10 && zoom_pct <= 400
    ensures bounded: result >= 6 && result <= 144
{
    let px = (pt * 96 * zoom_pct + 3600) / 7200;
    if px < 6 { return 6; }
    if px > 144 { return 144; }
    return px;
}

// ECMA-376 §20.1.2.3.31 / §20.1.2.3.34 OOXML theme color tint & shade transform.
// tint_pct in [0..100] blends toward white (100 = unchanged, 50 = 50% lighter).
// shade_pct in [0..100] scales toward black (100 = unchanged, 50 = 50% darker).
fn apply_ooxml_tint_shade(c: Rgba, tint_pct: i64, shade_pct: i64) -> Rgba {
    let t = clamp(tint_pct, 0, 100);
    let s = clamp(shade_pct, 0, 100);
    var r: i64 = c.r;
    var g: i64 = c.g;
    var b: i64 = c.b;
    if t < 100 {
        r = r + ((255 - r) * (100 - t) + 50) / 100;
        g = g + ((255 - g) * (100 - t) + 50) / 100;
        b = b + ((255 - b) * (100 - t) + 50) / 100;
    }
    if s < 100 {
        r = (r * s + 50) / 100;
        g = (g * s + 50) / 100;
        b = (b * s + 50) / 100;
    }
    return rgba(r, g, b, c.a);
}

fn draw_line(c: Canvas&, x0: i64, y0: i64, x1: i64, y1: i64, color: Rgba) {
    // Horizontal and vertical strokes already follow device pixel boundaries.
    if y0 == y1 { fill_rect(c,min(x0,x1),y0,abs(x1-x0)+1,1,color); return; }
    if x0 == x1 { fill_rect(c,x0,min(y0,y1),1,abs(y1-y0)+1,color); return; }
    let d = c.dpr;
    let steep = abs(y1-y0) > abs(x1-x0);
    let a = if steep { y0 } else { x0 };
    let b = if steep { y1 } else { x1 };
    let u = if steep { x0 } else { y0 };
    let v = if steep { x1 } else { y1 };
    let major = if steep { c.height } else { c.width };
    let minor = if steep { c.width } else { c.height };
    let start = min(a,b)*d;
    let end = max(a,b)*d;
    let origin = if a < b { u*d } else { v*d };
    let slope = ((v-u) as f64) / (b-a);
    let norm = 1.0 / sqrt(1.0+slope*slope);
    let offset = ((d-1) as f64)*0.5;
    let radius = (d as f64)*0.5;
    // Visit a narrow strip along the major axis, even for long clipped lines.
    var i = max(0,start);
    while i < min(major,end+d) {
        let t = (i-start) - offset;
        let centre = origin + offset + slope*t;
        let base = floor(centre) as i64;
        var j = max(0,base-2);
        while j < min(minor,base+4) {
            let delta = j - centre;
            let along = t + delta*slope*norm*norm;
            var dist = abs(delta)*norm;
            if along < 0.0 || along > (end-start) {
                let dt = if along < 0.0 { t } else { t-(end-start) };
                let dv = delta + dt*slope;
                dist = sqrt(dt*dt+dv*dv);
            }
            let coverage = radius+0.5-dist;
            if steep { paint_edge(c,j,i,color,coverage); }
            else { paint_edge(c,i,j,color,coverage); }
            j++;
        }
        i++;
    }
}

fn put_be32(out: u8[>..]&, n: u32) {
    out.push((n >> 24) as! u8);
    out.push(((n >> 16) & 255) as! u8);
    out.push(((n >> 8) & 255) as! u8);
    out.push((n & 255) as! u8);
}

fn png_chunk(out: u8[>..]&, kind: const u8[:], payload: const u8[:]) {
    put_be32(out, payload.len as u32);
    let start = out.len;
    out.append(kind);
    out.append(payload);
    let crc = hash::crc32(out[start..]);
    put_be32(out, crc);
}

fn encode_png(c: const Canvas&, out: u8[>..]&) -> bool {
    var compressed: u8[>..] = [];
    if c.width < 1 || c.height < 1 || !gzip::compress(c.pixels, 6, compressed) ||
        compressed.len < 18 || compressed[2] != 8 || compressed[3] != 0 {
        return false;
    }
    let sig: u8[8] = [137, 80, 78, 71, 13, 10, 26, 10];
    var ihdr: u8[>..] = [];
    put_be32(ihdr, c.width as u32);
    put_be32(ihdr, c.height as u32);
    let meta: u8[5] = [8, 6, 0, 0, 0];
    ihdr.append(meta[..]);
    var a: u32 = 1;
    var b: u32 = 0;
    for v in c.pixels {
        a = (a + v) % 65521;
        b = (b + a) % 65521;
    }
    var zlib_body: u8[>..] = [120, 156];
    zlib_body.append(compressed[10..compressed.len - 8]);
    put_be32(zlib_body, (b << 16) | a);
    out.append(sig[..]);
    png_chunk(out, "IHDR", ihdr);
    png_chunk(out, "IDAT", zlib_body);
    png_chunk(out, "IEND", "");
    return out.len <= 20971520;
}

struct ClipRect {
    x0: i64 = 0,
    y0: i64 = 0,
    x1: i64 = 0,
    y1: i64 = 0,
}

fn clip_intersect(a: ClipRect, b: ClipRect) -> ClipRect {
    let x0 = max(a.x0, b.x0);
    let y0 = max(a.y0, b.y0);
    let x1 = max(x0, min(a.x1, b.x1));
    let y1 = max(y0, min(a.y1, b.y1));
    return ClipRect { x0: x0, y0: y0, x1: x1, y1: y1 };
}

// Crisp WPS/Word-style 2px-amplitude anti-aliased wavy underline (spellcheck / <w:u w:val="wave"/>).
fn draw_wavy_underline(c: Canvas&, x: i64, y: i64, w: i64, color: Rgba) {
    if w < 3 { return; }
    var cx = x;
    var up = true;
    while cx < x + w {
        let nx = min(x + w, cx + 2);
        let y0 = if up { y + 1 } else { y - 1 };
        let y1 = if up { y - 1 } else { y + 1 };
        draw_line(c, cx, y0, nx, y1, color);
        cx = nx;
        up = !up;
    }
}

// Count non-background pixels inside a region (used by visual-parity ink density checks).
fn count_non_bg_pixels(c: const Canvas&, x: i64, y: i64, w: i64, h: i64, bg: Rgba) -> i64 {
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
            if px.r != bg.r || px.g != bg.g || px.b != bg.b { cnt++; }
            col++;
        }
        row++;
    }
    return cnt;
}
