// Pure-K PNG & BMP Image Decoder and Bilinear Alpha-Blended Blitter (Layer 0 Pure).
// Zero host I/O, anti-image-bomb bounded, bit-identical across platforms.
namespace raster;
import std;
import hash;
import koffice_policy;
import .canvas;

const MAX_IMAGE_DIM: i64 = 4096;
const MAX_IMAGE_PIXELS: i64 = 4194304; // 4M pixels (16 MiB RGBA8 ceiling)
const MAX_IMAGE_RAW: i64 = 20971520;   // 20 MiB compressed input ceiling

root struct Image {
    width: i64 = 0,
    height: i64 = 0,
    pixels: u8[>..] = [], // tightly packed RGBA8 (width * height * 4)
}

fn crop_image(img: Image&, l_pm: i64, t_pm: i64, r_pm: i64, b_pm: i64) {
    if img.width < 2 || img.height < 2 { return; }
    if img.pixels.len < img.width * img.height * 4 { return; }
    let cl = clamp(l_pm, 0, 900);
    let ct = clamp(t_pm, 0, 900);
    let cr = clamp(r_pm, 0, 900);
    let cb = clamp(b_pm, 0, 900);
    if cl == 0 && ct == 0 && cr == 0 && cb == 0 { return; }
    let x0 = (img.width * cl + 500) / 1000;
    let y0 = (img.height * ct + 500) / 1000;
    let x1 = img.width - (img.width * cr + 500) / 1000;
    let y1 = img.height - (img.height * cb + 500) / 1000;
    if x1 <= x0 || y1 <= y0 { return; }
    let nw = x1 - x0;
    let nh = y1 - y0;
    var dst: u8[>..] = [];
    for py in y0..y1 {
        let row_off = (py * img.width + x0) * 4;
        dst.append(img.pixels[row_off..row_off + nw * 4]);
    }
    img.width = nw;
    img.height = nh;
    img.pixels.clear();
    img.pixels.append(dst[..]);
}

fn mask_image_shape(img: Image&, shape_geom: i64) {
    if (shape_geom != 1 && shape_geom != 2) || img.width < 4 || img.height < 4 { return; }
    if img.pixels.len < img.width * img.height * 4 { return; }
    let w = img.width as f64;
    let h = img.height as f64;
    if shape_geom == 2 {
        let cx = w * 0.5;
        let cy = h * 0.5;
        let rx = max(1.0, cx);
        let ry = max(1.0, cy);
        for py in img.height {
            let dy = ((py as f64) + 0.5 - cy) / ry;
            let dy2 = dy * dy;
            for px in img.width {
                let dx = ((px as f64) + 0.5 - cx) / rx;
                let d2 = dx * dx + dy2;
                if d2 > 1.0 {
                    img.pixels[(py * img.width + px) * 4 + 3] = 0;
                }
            }
        }
    } else if shape_geom == 1 {
        let rad = max(2.0, min(w, h) / 6.0);
        let r2 = rad * rad;
        for py in img.height {
            let fy = (py as f64) + 0.5;
            var cy = -1.0;
            if fy < rad { cy = rad; }
            else if fy > h - rad { cy = h - rad; }
            if cy < 0.0 { continue; }
            let dy = fy - cy;
            let dy2 = dy * dy;
            for px in img.width {
                let fx = (px as f64) + 0.5;
                var cx = -1.0;
                if fx < rad { cx = rad; }
                else if fx > w - rad { cx = w - rad; }
                if cx < 0.0 { continue; }
                let dx = fx - cx;
                if dx * dx + dy2 > r2 {
                    img.pixels[(py * img.width + px) * 4 + 3] = 0;
                }
            }
        }
    }
}

// Anti-image-bomb pixel-count & RGBA8 byte-budget guard (<= 4M pixels = 16 MiB).
fn image_pixel_budget_ok(pixels: i64) -> bool
    ensures exact: result == (pixels >= 1 && pixels <= 4194304)
    ensures rgba_fits: !result || (pixels * 4 >= 4 && pixels * 4 <= 16777216)
{
    return pixels >= 1 && pixels <= MAX_IMAGE_PIXELS;
}

// Anti-image-bomb dimension bounds guard (1..4096 per axis).
fn image_dim_valid(w: i64, h: i64) -> bool
    ensures exact: result == (w >= 1 && h >= 1 && w <= 4096 && h <= 4096)
{
    return w >= 1 && h >= 1 && w <= MAX_IMAGE_DIM && h <= MAX_IMAGE_DIM;
}

fn image_dims_ok(w: i64, h: i64) -> bool {
    if !image_dim_valid(w, h) { return false; }
    return image_pixel_budget_ok(w * h);
}

// Helper: provably chooses one of a, b, c given non-negative distances pa, pb, pc.
fn paeth_select(a: i64, b: i64, c: i64, pa: i64, pb: i64, pc: i64) -> i64
    requires byte_inputs: a >= 0 && a <= 255 && b >= 0 && b <= 255 && c >= 0 && c <= 255 && pa >= 0 && pb >= 0 && pc >= 0
    ensures byte_range: result >= 0 && result <= 255
    ensures one_of_inputs: result == a || result == b || result == c
{
    if pa <= pb && pa <= pc { return a; }
    if pb <= pc { return b; }
    return c;
}

// RFC 2083 Section 6.6 Paeth filter predictor.
fn paeth_predictor(a: i64, b: i64, c: i64) -> i64 {
    let da = b - c;
    let db = a - c;
    let dc = a + b - 2 * c;
    let pa = if da >= 0 { da } else { -da };
    let pb = if db >= 0 { db } else { -db };
    let pc = if dc >= 0 { dc } else { -dc };
    return paeth_select(a, b, c, pa, pb, pc);
}

fn img_be32(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 4 > b.len { return -1; }
    let b0: i64 = b[off];
    let b1: i64 = b[off + 1];
    let b2: i64 = b[off + 2];
    let b3: i64 = b[off + 3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

fn img_le16(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 2 > b.len { return -1; }
    let b0: i64 = b[off];
    let b1: i64 = b[off + 1];
    return b0 | (b1 << 8);
}

fn img_le32(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 4 > b.len { return -1; }
    let b0: i64 = b[off];
    let b1: i64 = b[off + 1];
    let b2: i64 = b[off + 2];
    let b3: i64 = b[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn img_le32s(b: const u8[:], off: i64) -> i64 {
    let v = img_le32(b, off);
    if v < 0 { return 0; }
    return if v >= 2147483648 { v - 4294967296 } else { v };
}

// --- Pure-K RFC 1950 (zlib) + RFC 1951 (DEFLATE) Inflater for PNG IDAT ---
struct PngBitReader {
    pos: i64 = 0,
    buf: u64 = 0,
    cnt: i64 = 0,
    err: bool = false,
}

fn pbr_read(src: const u8[:], br: PngBitReader&, n: i64) -> i64 {
    if n == 0 { return 0; }
    while br.cnt < n {
        if br.pos >= src.len { br.err = true; return 0; }
        let b: u64 = src[br.pos];
        br.pos++;
        br.buf = br.buf | (b << (br.cnt as u64));
        br.cnt += 8;
    }
    let one: u64 = 1;
    let mask: u64 = (one << (n as u64)) - one;
    let val = (br.buf & mask) as i64;
    br.buf = br.buf >> (n as u64);
    br.cnt -= n;
    return val;
}

fn pbr_align(br: PngBitReader&) {
    let drop = br.cnt & 7;
    if drop > 0 {
        br.buf = br.buf >> (drop as u64);
        br.cnt -= drop;
    }
}

struct PngHuff {
    counts: i64[16] = [0; 16],
    syms: i64[320] = [0; 320],
}

fn phuff_build(lens: const i64[:], n: i64, t: PngHuff&) -> bool {
    for i in 16 { t.counts[i] = 0; }
    for i in n {
        let l = lens[i];
        if l < 0 || l > 15 { return false; }
        t.counts[l]++;
    }
    if t.counts[0] == n { return true; }
    var left: i64 = 1;
    for l in 1..16 {
        left = (left << 1) - t.counts[l];
        if left < 0 { return false; }
    }
    var offs: i64[16] = [0; 16];
    for l in 1..15 { offs[l + 1] = offs[l] + t.counts[l]; }
    for sym in n {
        let l = lens[sym];
        if l > 0 {
            let slot = offs[l];
            if slot >= 320 { return false; }
            t.syms[slot] = sym;
            offs[l] = slot + 1;
        }
    }
    return true;
}

fn phuff_decode(src: const u8[:], br: PngBitReader&, t: const PngHuff&) -> i64, bool {
    var code: i64 = 0;
    var first: i64 = 0;
    var idx: i64 = 0;
    for l in 1..16 {
        code = (code << 1) | pbr_read(src, br, 1);
        if br.err { return -1, false; }
        let cnt = t.counts[l];
        if code - cnt < first {
            let slot = idx + (code - first);
            if slot < 0 || slot >= 320 { return -1, false; }
            return t.syms[slot], true;
        }
        idx += cnt;
        first = (first + cnt) << 1;
    }
    return -1, false;
}

fn png_inflate_codes(
    src: const u8[:],
    br: PngBitReader&,
    litlen: const PngHuff&,
    dist_t: const PngHuff&,
    max_out: i64,
    out: u8[>..]&
) -> bool {
    let lb: i64[29] = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258];
    let le: i64[29] = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0];
    let db: i64[30] = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577];
    let de: i64[30] = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13];
    loop {
        let sym, ok = phuff_decode(src, br, litlen);
        if !ok || sym < 0 { return false; }
        if sym < 256 {
            if out.len + 1 > max_out { return false; }
            out.push(sym as! u8);
        } else if sym == 256 {
            return true;
        } else {
            let li = sym - 257;
            if li < 0 || li >= 29 { return false; }
            let length = lb[li] + pbr_read(src, br, le[li]);
            if br.err { return false; }
            let dsym, okd = phuff_decode(src, br, dist_t);
            if !okd || dsym < 0 || dsym >= 30 { return false; }
            let dist = db[dsym] + pbr_read(src, br, de[dsym]);
            if br.err || dist <= 0 || dist > out.len || out.len + length > max_out { return false; }
            for _ in length {
                let b = out[out.len - dist];
                out.push(b);
            }
        }
    }
}

fn png_inflate_zlib(src: const u8[:], max_out: i64, out: u8[>..]&) -> bool {
    out.clear();
    if src.len < 6 { return false; }
    let cmf: i64 = src[0];
    let flg: i64 = src[1];
    if (cmf & 0x0F) != 8 || (cmf >> 4) > 7 || ((cmf << 8) | flg) % 31 != 0 || (flg & 0x20) != 0 {
        return false;
    }
    let body = src[2..];
    var br = PngBitReader { .. };
    loop {
        let bfinal = pbr_read(body, br, 1);
        let btype = pbr_read(body, br, 2);
        if br.err { return false; }
        if btype == 0 {
            pbr_align(br);
            let len = pbr_read(body, br, 16);
            let nlen = pbr_read(body, br, 16);
            if br.err || ((len ^ nlen) & 0xFFFF) != 0xFFFF { return false; }
            if out.len + len > max_out { return false; }
            for _ in len {
                let b = pbr_read(body, br, 8);
                if br.err { return false; }
                out.push(b as! u8);
            }
        } else if btype == 1 {
            var ll: i64[288] = [0; 288];
            for i in 0..144 { ll[i] = 8; }
            for i in 144..256 { ll[i] = 9; }
            for i in 256..280 { ll[i] = 7; }
            for i in 280..288 { ll[i] = 8; }
            var dl: i64[32] = [5; 32];
            var litlen = PngHuff { .. };
            var dist_t = PngHuff { .. };
            if !phuff_build(ll[..], 288, litlen) || !phuff_build(dl[..], 32, dist_t) { return false; }
            if !png_inflate_codes(body, br, litlen, dist_t, max_out, out) { return false; }
        } else if btype == 2 {
            let hlit = pbr_read(body, br, 5) + 257;
            let hdist = pbr_read(body, br, 5) + 1;
            let hclen = pbr_read(body, br, 4) + 4;
            if br.err || hlit > 286 || hdist > 30 { return false; }
            let order: i64[19] = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15];
            var cl: i64[19] = [0; 19];
            for i in hclen {
                cl[order[i]] = pbr_read(body, br, 3);
                if br.err { return false; }
            }
            var cl_t = PngHuff { .. };
            if !phuff_build(cl[..], 19, cl_t) { return false; }
            let total = hlit + hdist;
            var all: i64[320] = [0; 320];
            var idx = 0;
            while idx < total {
                let s, ok = phuff_decode(body, br, cl_t);
                if !ok { return false; }
                if s < 16 {
                    all[idx] = s;
                    idx++;
                } else if s == 16 {
                    if idx == 0 { return false; }
                    let rep = 3 + pbr_read(body, br, 2);
                    if br.err || idx + rep > total { return false; }
                    let prev = all[idx - 1];
                    for _ in rep { all[idx] = prev; idx++; }
                } else if s == 17 {
                    let rep = 3 + pbr_read(body, br, 3);
                    if br.err || idx + rep > total { return false; }
                    for _ in rep { all[idx] = 0; idx++; }
                } else if s == 18 {
                    let rep = 11 + pbr_read(body, br, 7);
                    if br.err || idx + rep > total { return false; }
                    for _ in rep { all[idx] = 0; idx++; }
                } else {
                    return false;
                }
            }
            var litlen = PngHuff { .. };
            var dist_t = PngHuff { .. };
            if !phuff_build(all[0..hlit], hlit, litlen) || !phuff_build(all[hlit..total], hdist, dist_t) {
                return false;
            }
            if !png_inflate_codes(body, br, litlen, dist_t, max_out, out) { return false; }
        } else {
            return false;
        }
        if bfinal != 0 { break; }
    }
    pbr_align(br);
    let consumed = br.pos - (br.cnt / 8);
    let trail = 2 + consumed;
    if trail + 4 > src.len { return false; }
    let expected: u32 = ((src[trail] as u32) << 24) | ((src[trail + 1] as u32) << 16)
                      | ((src[trail + 2] as u32) << 8) | src[trail + 3];
    var s1: u32 = 1;
    var s2: u32 = 0;
    for b in out {
        s1 = (s1 + b) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    return ((s2 << 16) | s1) == expected;
}

// Decode a PNG file (8-bit Gray, RGB, Indexed/PLTE+tRNS, Gray+Alpha, RGBA; non-interlaced).
fn decode_png(raw: const u8[:], img: Image&) -> bool {
    img.width = 0;
    img.height = 0;
    img.pixels.clear();
    if raw.len < 33 || raw.len > MAX_IMAGE_RAW { return false; }
    let sig: u8[8] = [137, 80, 78, 71, 13, 10, 26, 10];
    for i in 8 { if raw[i] != sig[i] { return false; } }

    var w: i64 = 0;
    var h: i64 = 0;
    var color_type: i64 = -1;
    var got_ihdr = false;
    var got_iend = false;
    var plte: u8[>..] = [];
    var trns: u8[>..] = [];
    var idat: u8[>..] = [];

    var off: i64 = 8;
    while off + 12 <= raw.len {
        let clen = img_be32(raw, off);
        if clen < 0 || off + 12 + clen > raw.len { return false; }
        let kind = raw[off + 4..off + 8];
        let payload = raw[off + 8..off + 8 + clen];
        let stored_crc = img_be32(raw, off + 8 + clen) as u32;
        let calc_crc = hash::crc32(raw[off + 4..off + 8 + clen]);
        if stored_crc != calc_crc { return false; }

        if kind == "IHDR" {
            if got_ihdr || clen != 13 { return false; }
            w = img_be32(payload, 0);
            h = img_be32(payload, 4);
            let depth: i64 = payload[8];
            color_type = payload[9];
            let comp: i64 = payload[10];
            let flt: i64 = payload[11];
            let interlace: i64 = payload[12];
            if !image_dims_ok(w, h) || depth != 8 || comp != 0 || flt != 0 || interlace != 0 {
                return false;
            }
            if color_type != 0 && color_type != 2 && color_type != 3 && color_type != 4 && color_type != 6 {
                return false;
            }
            got_ihdr = true;
        } else if kind == "PLTE" {
            if !got_ihdr || clen % 3 != 0 || clen > 768 { return false; }
            plte.clear();
            plte.append(payload);
        } else if kind == "tRNS" {
            if !got_ihdr || clen > 256 { return false; }
            trns.clear();
            trns.append(payload);
        } else if kind == "IDAT" {
            if !got_ihdr || idat.len + clen > MAX_IMAGE_RAW { return false; }
            idat.append(payload);
        } else if kind == "IEND" {
            got_iend = true;
            break;
        }
        off += 12 + clen;
    }
    if !got_ihdr || !got_iend || idat.len == 0 { return false; }
    if color_type == 3 && plte.len < 3 { return false; }

    let bpp: i64 = if color_type == 6 { 4 } else if color_type == 2 { 3 }
                   else if color_type == 4 { 2 } else { 1 };
    let row_bytes = w * bpp;
    let expected_raw = h * (1 + row_bytes);
    var inflated: u8[>..] = [];
    if !png_inflate_zlib(idat[..], expected_raw, inflated) || inflated.len != expected_raw {
        return false;
    }

    // Reconstruct PNG scanline filters (0=None, 1=Sub, 2=Up, 3=Average, 4=Paeth)
    var recon: u8[>..] = [];
    recon.resize(h * row_bytes, 0);
    for y in h {
        let src_row = y * (1 + row_bytes);
        let dst_row = y * row_bytes;
        let ftype: i64 = inflated[src_row];
        if ftype < 0 || ftype > 4 { return false; }
        for x in row_bytes {
            let raw_b: i64 = inflated[src_row + 1 + x];
            let a: i64 = if x >= bpp { recon[dst_row + x - bpp] } else { 0 };
            let b: i64 = if y > 0 { recon[dst_row - row_bytes + x] } else { 0 };
            let c: i64 = if x >= bpp && y > 0 { recon[dst_row - row_bytes + x - bpp] } else { 0 };
            var pred: i64 = 0;
            if ftype == 1 { pred = a; }
            else if ftype == 2 { pred = b; }
            else if ftype == 3 { pred = (a + b) / 2; }
            else if ftype == 4 { pred = paeth_predictor(a, b, c); }
            recon[dst_row + x] = ((raw_b + pred) & 255) as! u8;
        }
    }

    // Convert reconstructed scanlines to tightly packed RGBA8
    img.width = w;
    img.height = h;
    img.pixels.resize(w * h * 4, 255);
    for y in h {
        let srow = y * row_bytes;
        let drow = y * w * 4;
        for x in w {
            let dp = drow + x * 4;
            if color_type == 6 {
                let sp = srow + x * 4;
                img.pixels[dp] = recon[sp];
                img.pixels[dp + 1] = recon[sp + 1];
                img.pixels[dp + 2] = recon[sp + 2];
                img.pixels[dp + 3] = recon[sp + 3];
            } else if color_type == 2 {
                let sp = srow + x * 3;
                img.pixels[dp] = recon[sp];
                img.pixels[dp + 1] = recon[sp + 1];
                img.pixels[dp + 2] = recon[sp + 2];
                img.pixels[dp + 3] = 255;
            } else if color_type == 0 {
                let g = recon[srow + x];
                img.pixels[dp] = g;
                img.pixels[dp + 1] = g;
                img.pixels[dp + 2] = g;
                img.pixels[dp + 3] = 255;
            } else if color_type == 4 {
                let sp = srow + x * 2;
                let g = recon[sp];
                img.pixels[dp] = g;
                img.pixels[dp + 1] = g;
                img.pixels[dp + 2] = g;
                img.pixels[dp + 3] = recon[sp + 1];
            } else {
                let idx: i64 = recon[srow + x];
                if idx * 3 + 2 >= plte.len { return false; }
                img.pixels[dp] = plte[idx * 3];
                img.pixels[dp + 1] = plte[idx * 3 + 1];
                img.pixels[dp + 2] = plte[idx * 3 + 2];
                img.pixels[dp + 3] = if idx < trns.len { trns[idx] } else { 255 };
            }
        }
    }
    return true;
}

// Decode uncompressed 24-bit (BGR) or 32-bit (BGRA) Windows BMP DIB images.
fn decode_bmp(raw: const u8[:], img: Image&) -> bool {
    img.width = 0;
    img.height = 0;
    img.pixels.clear();
    if raw.len < 54 || raw.len > MAX_IMAGE_RAW { return false; }
    if raw[0] != 'B' || raw[1] != 'M' { return false; }
    let data_off = img_le32(raw, 10);
    let dib_size = img_le32(raw, 14);
    let w = img_le32s(raw, 18);
    let h_signed = img_le32s(raw, 22);
    let planes = img_le16(raw, 26);
    let bpp = img_le16(raw, 28);
    let comp = img_le32(raw, 30);
    let top_down = h_signed < 0;
    let h = if top_down { -h_signed } else { h_signed };
    if dib_size < 40 || planes != 1 || (bpp != 24 && bpp != 32) || comp != 0 { return false; }
    if !image_dims_ok(w, h) || data_off < 54 || data_off >= raw.len { return false; }
    let bytes_per_px = bpp / 8;
    let stride = ((w * bytes_per_px + 3) / 4) * 4;
    if data_off + stride * h > raw.len { return false; }

    img.width = w;
    img.height = h;
    img.pixels.resize(w * h * 4, 255);
    for y in h {
        let src_y = if top_down { y } else { h - 1 - y };
        let srow = data_off + src_y * stride;
        let drow = y * w * 4;
        for x in w {
            let sp = srow + x * bytes_per_px;
            let dp = drow + x * 4;
            img.pixels[dp] = raw[sp + 2];     // R
            img.pixels[dp + 1] = raw[sp + 1]; // G
            img.pixels[dp + 2] = raw[sp];     // B
            img.pixels[dp + 3] = if bytes_per_px == 4 { raw[sp + 3] } else { 255 };
        }
    }
    return true;
}

// Blit an Image 1:1 onto Canvas at logical (lx, ly) with alpha blending.
fn blit_image(c: Canvas&, img: const Image&, lx: i64, ly: i64) -> bool {
    if !image_dims_ok(img.width, img.height) || img.pixels.len != img.width * img.height * 4 {
        return false;
    }
    return blit_image_scaled(c, img, lx, ly, img.width, img.height);
}

// Bilinear-filtered alpha-blended image draw onto Canvas at logical (lx, ly, lw, lh).
fn blit_image_scaled(c: Canvas&, img: const Image&, lx: i64, ly: i64, lw: i64, lh: i64) -> bool {
    if !image_dims_ok(img.width, img.height) || img.pixels.len != img.width * img.height * 4 {
        return false;
    }
    if lw <= 0 || lh <= 0 { return false; }
    let d = c.dpr;
    let dx0 = lx * d;
    let dy0 = ly * d;
    let dw = lw * d;
    let dh = lh * d;
    let x0 = max(0, dx0);
    let y0 = max(0, dy0);
    let x1 = min(c.width, dx0 + dw);
    let y1 = min(c.height, dy0 + dh);
    if x0 >= x1 || y0 >= y1 { return true; }

    let sw = img.width;
    let sh = img.height;
    var py = y0;
    while py < y1 {
        let fy: f64 = ((py - dy0) as f64 + 0.5) * (sh as f64) / (dh as f64) - 0.5;
        let iy0 = clamp(floor(fy) as i64, 0, sh - 1);
        let iy1 = min(sh - 1, iy0 + 1);
        let ty = clamp(fy - (iy0 as f64), 0.0, 1.0);
        let wy1 = (ty * 256.0) as i64;
        let wy0 = 256 - wy1;
        var px = x0;
        while px < x1 {
            let fx: f64 = ((px - dx0) as f64 + 0.5) * (sw as f64) / (dw as f64) - 0.5;
            let ix0 = clamp(floor(fx) as i64, 0, sw - 1);
            let ix1 = min(sw - 1, ix0 + 1);
            let tx = clamp(fx - (ix0 as f64), 0.0, 1.0);
            let wx1 = (tx * 256.0) as i64;
            let wx0 = 256 - wx1;

            let p00 = (iy0 * sw + ix0) * 4;
            let p10 = (iy0 * sw + ix1) * 4;
            let p01 = (iy1 * sw + ix0) * 4;
            let p11 = (iy1 * sw + ix1) * 4;
            let w00 = wx0 * wy0;
            let w10 = wx1 * wy0;
            let w01 = wx0 * wy1;
            let w11 = wx1 * wy1;

            let r = (img.pixels[p00] * w00 + img.pixels[p10] * w10 + img.pixels[p01] * w01 + img.pixels[p11] * w11 + 32768) >> 16;
            let g = (img.pixels[p00 + 1] * w00 + img.pixels[p10 + 1] * w10 + img.pixels[p01 + 1] * w01 + img.pixels[p11 + 1] * w11 + 32768) >> 16;
            let b = (img.pixels[p00 + 2] * w00 + img.pixels[p10 + 2] * w10 + img.pixels[p01 + 2] * w01 + img.pixels[p11 + 2] * w11 + 32768) >> 16;
            let a = (img.pixels[p00 + 3] * w00 + img.pixels[p10 + 3] * w10 + img.pixels[p01 + 3] * w01 + img.pixels[p11 + 3] * w11 + 32768) >> 16;
            set_pixel(c, px, py, rgba(r, g, b, a));
            px++;
        }
        py++;
    }
    return true;
}

fn jpeg_mcu_bounds(w: i64, h: i64, x: i64, y: i64) -> bool
    requires valid: w >= 1 && w <= 4096 && h >= 1 && h <= 4096
    ensures in_bounds: result == (x >= 0 && x < w && y >= 0 && y < h)
{
    return x >= 0 && x < w && y >= 0 && y < h;
}

// Decode raw uncompressed/inflated pixel buffer (1=Gray, 3=RGB, 4=CMYK) into RGBA Image.
fn decode_raw_pixels(raw: const u8[:], w: i64, h: i64, comps: i64, out: Image&) -> bool {
    if w < 1 || h < 1 || w > 4096 || h > 4096 || (comps != 1 && comps != 3 && comps != 4) { return false; }
    let need = w * h * comps;
    if raw.len < need { return false; }
    out.width = w;
    out.height = h;
    out.pixels.clear();
    out.pixels.resize(w * h * 4, 255);
    for i in w * h {
        let dst = i * 4;
        if comps == 1 {
            let v = raw[i];
            out.pixels[dst] = v; out.pixels[dst + 1] = v; out.pixels[dst + 2] = v; out.pixels[dst + 3] = 255;
        } else if comps == 3 {
            let s = i * 3;
            out.pixels[dst] = raw[s]; out.pixels[dst + 1] = raw[s + 1]; out.pixels[dst + 2] = raw[s + 2]; out.pixels[dst + 3] = 255;
        } else {
            let s = i * 4;
            let c0 = raw[s] as i64; let m0 = raw[s + 1] as i64; let y0 = raw[s + 2] as i64; let k0 = raw[s + 3] as i64;
            out.pixels[dst] = ((255 - c0) * (255 - k0) / 255) as! u8;
            out.pixels[dst + 1] = ((255 - m0) * (255 - k0) / 255) as! u8;
            out.pixels[dst + 2] = ((255 - y0) * (255 - k0) / 255) as! u8;
            out.pixels[dst + 3] = 255;
        }
    }
    return true;
}

// Pure-K Baseline DCT JPEG decoder (SOF0, 8-bit, 1-comp Gray or 3-comp YCbCr 4:4:4 / 4:2:2 / 4:2:0).
const JPEG_ZIGZAG: i64[64] = [
     0,  1,  8, 16,  9,  2,  3, 10,
    17, 24, 32, 25, 18, 11,  4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13,  6,  7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
];

struct JpegHuff {
    valid: bool = false,
    counts: i64[17] = [0; 17],
    symbols: u8[256] = [0; 256],
    codes: i64[256] = [0; 256],
    max_code: i64[17] = [-1; 17],
    min_code: i64[17] = [0; 17],
    val_ptr: i64[17] = [0; 17],
}

struct JpegBits {
    pos: i64 = 0,
    buf: u32 = 0,
    nbits: i64 = 0,
    eof: bool = false,
}

fn jpeg_fill(raw: const u8[:], b: JpegBits&) {
    while b.nbits <= 24 && !b.eof {
        if b.pos >= raw.len { b.eof = true; break; }
        let byte = raw[b.pos];
        b.pos++;
        if byte == 0xFF {
            if b.pos >= raw.len { b.eof = true; break; }
            let nxt = raw[b.pos];
            if nxt == 0x00 {
                b.pos++;
            } else {
                // Marker encountered; stop feeding scan bits.
                b.pos--;
                b.eof = true;
                break;
            }
        }
        b.buf = (b.buf << 8) | byte;
        b.nbits += 8;
    }
}

fn jpeg_get_bits(raw: const u8[:], b: JpegBits&, n: i64) -> i64 {
    if n <= 0 { return 0; }
    jpeg_fill(raw, b);
    if b.nbits < n {
        let rem = b.nbits;
        let v = if rem > 0 { ((b.buf >> (b.nbits - rem)) & ((1 << rem) - 1)) as i64 } else { 0 };
        b.nbits = 0;
        return v << (n - rem);
    }
    let shift = b.nbits - n;
    let mask: u32 = (1 << n) - 1;
    let v = ((b.buf >> shift) & mask) as i64;
    b.nbits -= n;
    return v;
}

fn jpeg_huff_decode(raw: const u8[:], b: JpegBits&, h: const JpegHuff&) -> i64 {
    if !h.valid { return -1; }
    var code: i64 = 0;
    for len in 1..17 {
        code = (code << 1) | jpeg_get_bits(raw, b, 1);
        if h.max_code[len] >= 0 && code <= h.max_code[len] {
            let idx = h.val_ptr[len] + (code - h.min_code[len]);
            if idx >= 0 && idx < 256 { return h.symbols[idx]; }
            return -1;
        }
    }
    return -1;
}

fn jpeg_extend(v: i64, nbits: i64) -> i64 {
    if nbits <= 0 { return 0; }
    let vt = 1 << (nbits - 1);
    if v < vt { return v - ((1 << nbits) - 1); }
    return v;
}

fn jpeg_idct_block(coeffs: const i64[64], out: i64[64]&) {
    var tmp: f64[64] = [0.0; 64];
    let c_scale: f64 = 0.7071067811865475;
    let pi8: f64 = 3.141592653589793 / 16.0;
    for r in 8 {
        for x in 8 {
            var sum = 0.0;
            for u in 8 {
                let cv = coeffs[r * 8 + u];
                if cv == 0 { continue; }
                let au = if u == 0 { c_scale } else { 1.0 };
                sum += au * cv * cos((2 * x + 1) * u * pi8);
            }
            tmp[r * 8 + x] = sum * 0.5;
        }
    }
    for col in 8 {
        for y in 8 {
            var sum = 0.0;
            for v in 8 {
                let tv = tmp[v * 8 + col];
                if tv == 0.0 { continue; }
                let av = if v == 0 { c_scale } else { 1.0 };
                sum += av * tv * cos((2 * y + 1) * v * pi8);
            }
            let val = trunc(sum * 0.5 + 128.5) as i64;
            out[y * 8 + col] = clamp(val, 0, 255);
        }
    }
}

fn decode_jpeg(raw: const u8[:], out: Image&) -> bool {
    if raw.len < 4 || raw[0] != 0xFF || raw[1] != 0xD8 { return false; }
    var dqt: i64[256] = [16; 256];
    var huff_dc: JpegHuff[4] = [JpegHuff { .. }; 4];
    var huff_ac: JpegHuff[4] = [JpegHuff { .. }; 4];
    var width: i64 = 0;
    var height: i64 = 0;
    var ncomp: i64 = 0;
    var comp_id: i64[4] = [0; 4];
    var comp_hs: i64[4] = [1; 4];
    var comp_vs: i64[4] = [1; 4];
    var comp_qt: i64[4] = [0; 4];
    var comp_dc: i64[4] = [0; 4];
    var comp_ac: i64[4] = [0; 4];
    var max_h: i64 = 1;
    var max_v: i64 = 1;
    var scan_pos: i64 = -1;
    var pos: i64 = 2;
    while pos + 1 < raw.len {
        if raw[pos] != 0xFF { pos++; continue; }
        while pos < raw.len && raw[pos] == 0xFF { pos++; }
        if pos >= raw.len { break; }
        let marker = raw[pos];
        pos++;
        if marker == 0xD9 { break; }
        if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { continue; }
        if pos + 2 > raw.len { return false; }
        let seg_len = ((raw[pos] as i64) << 8) | (raw[pos + 1] as i64);
        if seg_len < 2 || pos + seg_len > raw.len { return false; }
        let seg_end = pos + seg_len;
        let body = pos + 2;
        if marker == 0xC2 { return false; } // Progressive SOF2 unsupported -> fail cleanly
        if marker == 0xDB {
            var p = body;
            while p < seg_end {
                let pq = (raw[p] >> 4) & 0xF;
                let tq = (raw[p] & 0xF) as i64;
                p++;
                if tq >= 4 { return false; }
                let step = if pq == 0 { 1 } else { 2 };
                if p + 64 * step > seg_end { return false; }
                for k in 64 {
                    let qv = if pq == 0 { raw[p + k] as i64 } else { ((raw[p + k * 2] as i64) << 8) | (raw[p + k * 2 + 1] as i64) };
                    dqt[tq * 64 + JPEG_ZIGZAG[k]] = max(1, qv);
                }
                p += 64 * step;
            }
        } else if marker == 0xC0 {
            if body + 6 > seg_end { return false; }
            if raw[body] != 8 { return false; }
            height = ((raw[body + 1] as i64) << 8) | (raw[body + 2] as i64);
            width = ((raw[body + 3] as i64) << 8) | (raw[body + 4] as i64);
            ncomp = raw[body + 5] as i64;
            if width < 1 || height < 1 || width > 4096 || height > 4096 || (ncomp != 1 && ncomp != 3) { return false; }
            if body + 6 + ncomp * 3 > seg_end { return false; }
            for ci in ncomp {
                let o = body + 6 + ci * 3;
                comp_id[ci] = raw[o] as i64;
                comp_hs[ci] = max(1, min(2, ((raw[o + 1] >> 4) & 0xF) as i64));
                comp_vs[ci] = max(1, min(2, (raw[o + 1] & 0xF) as i64));
                comp_qt[ci] = min(3, raw[o + 2] as i64);
                max_h = max(max_h, comp_hs[ci]);
                max_v = max(max_v, comp_vs[ci]);
            }
        } else if marker == 0xC4 {
            var p = body;
            while p < seg_end {
                let tc = (raw[p] >> 4) & 0xF;
                let th = (raw[p] & 0xF) as i64;
                p++;
                if th >= 4 || p + 16 > seg_end { return false; }
                var h = JpegHuff { valid: true, .. };
                var total = 0;
                for len in 1..17 {
                    h.counts[len] = raw[p + len - 1] as i64;
                    total += h.counts[len];
                }
                p += 16;
                if total > 256 || p + total > seg_end { return false; }
                for k in total { h.symbols[k] = raw[p + k]; }
                p += total;
                var code = 0;
                var si = 0;
                for len in 1..17 {
                    if h.counts[len] > 0 {
                        h.min_code[len] = code;
                        h.val_ptr[len] = si;
                        si += h.counts[len];
                        code += h.counts[len];
                        h.max_code[len] = code - 1;
                    } else {
                        h.max_code[len] = -1;
                    }
                    code <<= 1;
                }
                if tc == 0 { huff_dc[th] = h; } else { huff_ac[th] = h; }
            }
        } else if marker == 0xDA {
            if body + 1 > seg_end { return false; }
            let ns = raw[body] as i64;
            if ns != ncomp || body + 1 + ns * 2 > seg_end { return false; }
            for si in ns {
                let cid = raw[body + 1 + si * 2] as i64;
                let tbl = raw[body + 2 + si * 2];
                for ci in ncomp {
                    if comp_id[ci] == cid {
                        comp_dc[ci] = min(3, ((tbl >> 4) & 0xF) as i64);
                        comp_ac[ci] = min(3, (tbl & 0xF) as i64);
                    }
                }
            }
            scan_pos = seg_end;
            break;
        }
        pos = seg_end;
    }
    if scan_pos < 0 || width < 1 || height < 1 || ncomp < 1 { return false; }
    out.width = width;
    out.height = height;
    out.pixels.clear();
    out.pixels.resize(width * height * 4, 255);
    var bits = JpegBits { pos: scan_pos, .. };
    var prev_dc: i64[4] = [0; 4];
    let mcu_w = max_h * 8;
    let mcu_h = max_v * 8;
    let mcus_x = (width + mcu_w - 1) / mcu_w;
    let mcus_y = (height + mcu_h - 1) / mcu_h;
    var y_buf: i64[256] = [0; 256];
    var cb_buf: i64[256] = [128; 256];
    var cr_buf: i64[256] = [128; 256];
    var blk: i64[64] = [0; 64];
    var pix: i64[64] = [0; 64];
    for my in mcus_y {
        for mx in mcus_x {
            for ci in ncomp {
                let hs = comp_hs[ci];
                let vs = comp_vs[ci];
                let qt = comp_qt[ci];
                for bv in vs {
                    for bh in hs {
                        for k in 64 { blk[k] = 0; }
                        let s = jpeg_huff_decode(raw, bits, huff_dc[comp_dc[ci]]);
                        if s < 0 { return false; }
                        let dc_diff = if s > 0 { jpeg_extend(jpeg_get_bits(raw, bits, s), s) } else { 0 };
                        prev_dc[ci] += dc_diff;
                        blk[0] = prev_dc[ci] * dqt[qt * 64];
                        var k = 1;
                        while k < 64 {
                            let rs = jpeg_huff_decode(raw, bits, huff_ac[comp_ac[ci]]);
                            if rs < 0 { return false; }
                            if rs == 0 { break; }
                            let run = (rs >> 4) & 0xF;
                            let sz = rs & 0xF;
                            k += run;
                            if k >= 64 { break; }
                            if sz > 0 {
                                let ac = jpeg_extend(jpeg_get_bits(raw, bits, sz), sz);
                                blk[JPEG_ZIGZAG[k]] = ac * dqt[qt * 64 + JPEG_ZIGZAG[k]];
                            }
                            k++;
                        }
                        jpeg_idct_block(blk, pix);
                        for py in 8 {
                            for px in 8 {
                                let gx = bh * 8 + px;
                                let gy = bv * 8 + py;
                                let idx16 = gy * 16 + gx;
                                if ci == 0 { y_buf[idx16] = pix[py * 8 + px]; }
                                else if ci == 1 { cb_buf[idx16] = pix[py * 8 + px]; }
                                else { cr_buf[idx16] = pix[py * 8 + px]; }
                            }
                        }
                    }
                }
            }
            for dy in mcu_h {
                let iy = my * mcu_h + dy;
                if iy >= height { break; }
                for dx in mcu_w {
                    let ix = mx * mcu_w + dx;
                    if ix >= width { break; }
                    if !jpeg_mcu_bounds(width, height, ix, iy) { continue; }
                    let yv = y_buf[(dy * comp_vs[0] / max_v) * 16 + (dx * comp_hs[0] / max_h)];
                    let dst = (iy * width + ix) * 4;
                    if ncomp == 1 {
                        let g = clamp(yv, 0, 255) as! u8;
                        out.pixels[dst] = g; out.pixels[dst + 1] = g; out.pixels[dst + 2] = g; out.pixels[dst + 3] = 255;
                    } else {
                        let cb = cb_buf[(dy * comp_vs[1] / max_v) * 16 + (dx * comp_hs[1] / max_h)] - 128;
                        let cr = cr_buf[(dy * comp_vs[2] / max_v) * 16 + (dx * comp_hs[2] / max_h)] - 128;
                        let r = clamp(yv + ((359 * cr) >> 8), 0, 255) as! u8;
                        let g = clamp(yv - ((88 * cb + 183 * cr) >> 8), 0, 255) as! u8;
                        let b = clamp(yv + ((454 * cb) >> 8), 0, 255) as! u8;
                        out.pixels[dst] = r; out.pixels[dst + 1] = g; out.pixels[dst + 2] = b; out.pixels[dst + 3] = 255;
                    }
                }
            }
        }
    }
    return true;
}
