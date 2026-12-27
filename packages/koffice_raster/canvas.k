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
    cmap4_off: i64 = -1,
    cmap12_off: i64 = -1,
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

fn fill_rounded_rect(c: Canvas&, lx: i64, ly: i64, lw: i64, lh: i64, lr: i64, color: Rgba) {
    let d = c.dpr;
    let x = lx * d;
    let y = ly * d;
    let w = lw * d;
    let h = lh * d;
    let radius = lr * d;
    if w <= 0 || h <= 0 { return; }
    let r = min(radius, min(w / 2, h / 2));
    if r <= 0 { fill_device_rect(c, x, y, w, h, color); return; }
    let x0 = max(0, x);
    let y0 = max(0, y);
    let x1 = min(c.width, x + w);
    let y1 = min(c.height, y + h);
    let r2 = r * r;
    var py = y0;
    while py < y1 {
        var px = x0;
        while px < x1 {
            var inside = true;
            if px < x + r && py < y + r {
                let dx = x + r - px;
                let dy = y + r - py;
                inside = dx * dx + dy * dy <= r2;
            } else if px >= x + w - r && py < y + r {
                let dx = px - (x + w - r - 1);
                let dy = y + r - py;
                inside = dx * dx + dy * dy <= r2;
            } else if px < x + r && py >= y + h - r {
                let dx = x + r - px;
                let dy = py - (y + h - r - 1);
                inside = dx * dx + dy * dy <= r2;
            } else if px >= x + w - r && py >= y + h - r {
                let dx = px - (x + w - r - 1);
                let dy = py - (y + h - r - 1);
                inside = dx * dx + dy * dy <= r2;
            }
            if inside { set_pixel(c, px, py, color); }
            px++;
        }
        py++;
    }
}

fn stroke_rect(c: Canvas&, x: i64, y: i64, w: i64, h: i64, thickness: i64, color: Rgba) {
    if w <= 0 || h <= 0 || thickness <= 0 { return; }
    fill_rect(c, x, y, w, thickness, color);
    fill_rect(c, x, y + h - thickness, w, thickness, color);
    fill_rect(c, x, y, thickness, h, color);
    fill_rect(c, x + w - thickness, y, thickness, h, color);
}

fn draw_line(c: Canvas&, x0_in: i64, y0_in: i64, xe: i64, ye: i64, color: Rgba) {
    let d = c.dpr;
    var x0 = x0_in * d;
    var y0 = y0_in * d;
    let x1 = xe * d;
    let y1 = ye * d;
    let dx = abs(x1 - x0);
    let sx = if x0 < x1 { 1 } else { -1 };
    let dy = -abs(y1 - y0);
    let sy = if y0 < y1 { 1 } else { -1 };
    var err = dx + dy;
    var steps = 0;
    while steps < 8192 {
        set_pixel(c, x0, y0, color);
        if d == 2 {
            if dx >= -dy { set_pixel(c, x0, y0 + 1, color); }
            else { set_pixel(c, x0 + 1, y0, color); }
        }
        if x0 == x1 && y0 == y1 { break; }
        let e2 = 2 * err;
        if e2 >= dy { err += dy; x0 += sx; }
        if e2 <= dx { err += dx; y0 += sy; }
        steps++;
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
