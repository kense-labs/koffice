// TrueType and CFF OpenType font selection, measurements and rasterization.
namespace raster;
import std;
import koffice_policy;
import .canvas;
import .cff;
import .outline_raster;

fn be16(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 2 > b.len { return 0; }
    let hi: i64 = b[off];
    let lo: i64 = b[off + 1];
    return (hi << 8) | lo;
}

fn be16_signed(b: const u8[:], off: i64) -> i64 {
    let v = be16(b, off);
    return if v >= 32768 { v - 65536 } else { v };
}

fn be32(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 4 > b.len { return 0; }
    let b0: i64 = b[off];
    let b1: i64 = b[off + 1];
    let b2: i64 = b[off + 2];
    let b3: i64 = b[off + 3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

// Parse SFNT (TrueType 0x00010000 or OpenType OTTO) tables from memory bytes.
fn parse_ttf_face(data: const u8[:]) -> TtfFace {
    var f = TtfFace { .. };
    if data.len < 12 { return f; }
    let sfnt = be32(data, 0);
    if sfnt == 0x4F54544F { f.is_otf = true; } // "OTTO"
    else if sfnt != 0x00010000 && sfnt != 0x74727565 { return f; }

    let num_tables = be16(data, 4);
    if num_tables <= 0 || num_tables > 256 || 12 + num_tables * 16 > data.len { return f; }

    for ti in num_tables {
        let rec = 12 + ti * 16;
        let tag = data[rec..rec + 4];
        let toff = be32(data, rec + 8);
        let tlen = be32(data, rec + 12);
        if toff < 0 || tlen <= 0 || toff + tlen > data.len { continue; }
        if tag == "head" { f.head_off = toff; }
        else if tag == "hhea" { f.hhea_off = toff; }
        else if tag == "maxp" { f.maxp_off = toff; }
        else if tag == "hmtx" { f.hmtx_off = toff; }
        else if tag == "cmap" { f.cmap_off = toff; }
        else if tag == "loca" { f.loca_off = toff; }
        else if tag == "CFF " { f.cff_off = toff; f.cff_len = tlen; }
        else if tag == "kern" { f.kern_off = toff; f.kern_len = tlen; }
        else if tag == "GPOS" { f.gpos_off = toff; f.gpos_len = tlen; }
        else if tag == "glyf" { f.glyf_off = toff; }
    }

    if f.head_off >= 0 && f.head_off + 52 <= data.len {
        let upem = be16(data, f.head_off + 18);
        if upem > 0 { f.units_per_em = upem; }
        f.index_to_loc_fmt = be16_signed(data, f.head_off + 50);
    }
    if f.hhea_off >= 0 && f.hhea_off + 36 <= data.len {
        f.ascent = be16_signed(data, f.hhea_off + 4);
        f.descent = be16_signed(data, f.hhea_off + 6);
        f.num_hmetrics = be16(data, f.hhea_off + 34);
    }
    if f.maxp_off >= 0 && f.maxp_off + 6 <= data.len {
        f.num_glyphs = be16(data, f.maxp_off + 4);
    }
    if f.cmap_off >= 0 && f.cmap_off + 4 <= data.len {
        let nsub = be16(data, f.cmap_off + 2);
        for si in min(nsub, 32) {
            let srec = f.cmap_off + 4 + si * 8;
            if srec + 8 > data.len { break; }
            let sub_off = f.cmap_off + be32(data, srec + 4);
            if sub_off < 0 || sub_off + 4 > data.len { continue; }
            let fmt = be16(data, sub_off);
            if fmt == 4 && f.cmap4_off < 0 { f.cmap4_off = sub_off; }
            else if fmt == 12 && f.cmap12_off < 0 { f.cmap12_off = sub_off; }
        }
    }
    if f.cff_off >= 0 {
        var font = CffFont { .. };
        if !cff_font(data[f.cff_off..f.cff_off+f.cff_len], f.num_glyphs, font) { return f; }
    }
    f.valid = f.head_off >= 0 && f.cmap_off >= 0 && f.num_glyphs > 0 && f.num_hmetrics > 0 &&
              f.num_hmetrics <= f.num_glyphs && f.hmtx_off >= 0 && (f.cmap4_off >= 0 || f.cmap12_off >= 0)
              && (f.cff_off >= 0 || (f.glyf_off >= 0 && f.loca_off >= 0));
    if f.valid {
        for cp in 32..127 {
            let gid = ttf_glyph_id(f, data, cp);
            f.ascii_gid[cp] = gid;
            let idx = if gid < f.num_hmetrics { gid } else { f.num_hmetrics - 1 };
            f.ascii_adv_u[cp] = be16(data, f.hmtx_off + idx * 4);
        }
        f.ascii_ready = true;
    }
    return f;
}

// Map Unicode codepoint to Glyph ID via O(1) ASCII cache or cmap Format 12 / Format 4.
fn ttf_glyph_id(f: TtfFace, data: const u8[:], cp: i64) -> i64 {
    if !f.valid || cp < 0 { return 0; }
    if f.ascii_ready && cp >= 32 && cp < 127 { return f.ascii_gid[cp]; }
    if f.cmap12_off >= 0 && f.cmap12_off + 16 <= data.len {
        let ngroups = be32(data, f.cmap12_off + 12);
        var lo = 0;
        var hi = ngroups - 1;
        while lo <= hi {
            let mid = (lo + hi) / 2;
            let goff = f.cmap12_off + 16 + mid * 12;
            let start_c = be32(data, goff);
            let end_c = be32(data, goff + 4);
            if cp < start_c { hi = mid - 1; }
            else if cp > end_c { lo = mid + 1; }
            else { return be32(data, goff + 8) + (cp - start_c); }
        }
    }
    if f.cmap4_off >= 0 && cp <= 0xFFFF && f.cmap4_off + 14 <= data.len {
        let seg_x2 = be16(data, f.cmap4_off + 6);
        let seg_cnt = seg_x2 / 2;
        let end_base = f.cmap4_off + 14;
        let start_base = end_base + seg_x2 + 2;
        let delta_base = start_base + seg_x2;
        let range_base = delta_base + seg_x2;
        if range_base + seg_x2 > data.len { return 0; }
        var lo = 0;
        var hi = seg_cnt - 1;
        while lo <= hi {
            let i = (lo + hi) / 2;
            let ec = be16(data, end_base + i * 2);
            let sc = be16(data, start_base + i * 2);
            if cp < sc { hi = i - 1; }
            else if cp > ec { lo = i + 1; }
            else {
                let delta = be16_signed(data, delta_base + i * 2);
                let roff = be16(data, range_base + i * 2);
                if roff == 0 {
                    return (cp + delta) & 0xFFFF;
                }
                let idx_off = range_base + i * 2 + roff + (cp - sc) * 2;
                let gid = be16(data, idx_off);
                if gid == 0 { return 0; }
                return (gid + delta) & 0xFFFF;
            }
        }
    }
    return 0;
}

// Read horizontal advance width in pixels from `hmtx` for glyph `gid`.
fn ttf_advance_px(f: TtfFace, data: const u8[:], gid: i64, px_size: i64) -> i64 {
    if !f.valid || f.hmtx_off < 0 || f.num_hmetrics <= 0 || f.units_per_em <= 0 {
        return max(4, (px_size * 6) / 10);
    }
    let idx = if gid < f.num_hmetrics { gid } else { f.num_hmetrics - 1 };
    let adv = be16(data, f.hmtx_off + idx * 4);
    let px = (adv * px_size + f.units_per_em / 2) / f.units_per_em;
    return max(3, px);
}

// TrueType `kern` Format 0 binary-search kerning pair lookup (pure K, bounds-checked).
fn ttf_kern_px(f: TtfFace, data: const u8[:], left_gid: i64, right_gid: i64, px_size: i64) -> i64 {
    if !f.valid || f.kern_off < 0 || f.kern_len < 18 || f.units_per_em <= 0 { return 0; }
    if left_gid <= 0 || right_gid <= 0 || left_gid > 65535 || right_gid > 65535 { return 0; }
    let base = f.kern_off;
    let end = min(data.len, base + f.kern_len);
    if base + 18 > end { return 0; }
    let version = be16(data, base);
    if version != 0 { return 0; }
    let n_tables = min(be16(data, base + 2), 8);
    var sub = base + 4;
    let target = (left_gid << 16) | right_gid;
    for _ in n_tables {
        if sub + 6 > end { break; }
        let sub_len = be16(data, sub + 2);
        let cov = be16(data, sub + 4);
        let fmt = (cov >> 8) & 0xFF;
        let horiz = (cov & 1) != 0;
        if sub_len < 14 || sub + sub_len > end { break; }
        if fmt == 0 && horiz && sub + 14 <= end {
            let n_pairs = be16(data, sub + 6);
            let pairs_off = sub + 14;
            if n_pairs > 0 && pairs_off + n_pairs * 6 <= sub + sub_len {
                var lo = 0;
                var hi = n_pairs - 1;
                while lo <= hi {
                    let mid = (lo + hi) / 2;
                    let poff = pairs_off + mid * 6;
                    let key = (be16(data, poff) << 16) | be16(data, poff + 2);
                    if target < key { hi = mid - 1; }
                    else if target > key { lo = mid + 1; }
                    else {
                        let val = be16_signed(data, poff + 4);
                        if val == 0 { return 0; }
                        let half = f.units_per_em / 2;
                        let adj = if val < 0 { (val * px_size - half) / f.units_per_em }
                                  else { (val * px_size + half) / f.units_per_em };
                        return clamp(adj, -px_size / 2, px_size / 2);
                    }
                }
            }
        }
        sub += sub_len;
    }
    return 0;
}

// WPS / GB-T 9704 CJK adjacent punctuation optical compression (中文连续标点挤压).
fn is_cjk_close_punct(cp: i64) -> bool {
    return cp == 0xFF0C || cp == 0x3002 || cp == 0x3001 || cp == 0xFF1B ||
           cp == 0xFF1A || cp == 0xFF1F || cp == 0xFF01 || cp == 0x201D ||
           cp == 0x2019 || cp == 0xFF09 || cp == 0x3011 || cp == 0x300B ||
           cp == 0x300D || cp == 0x300F;
}

fn is_cjk_open_punct(cp: i64) -> bool {
    return cp == 0x201C || cp == 0x2018 || cp == 0xFF08 || cp == 0x3010 ||
           cp == 0x300A || cp == 0x300C || cp == 0x300E;
}

fn cjk_punct_compress_px(prev_cp: i64, cur_cp: i64, px_size: i64) -> i64 {
    if px_size < 8 || prev_cp <= 0 || cur_cp <= 0 { return 0; }
    if is_cjk_close_punct(prev_cp) && (is_cjk_open_punct(cur_cp) || is_cjk_close_punct(cur_cp)) {
        return -max(1, (px_size * 35 + 50) / 100);
    }
    return 0;
}

// Measure UTF-8 string width in pixels using real TTF `hmtx` metrics if available, or deterministic fallback.
fn measure_text_ttf(f: TtfFace, data: const u8[:], text: const u8[:], px_size: i64) -> i64, i64 {
    let sz = clamp(px_size, 6, 144);
    var total_w = 0;
    each_utf8(text) { cp =>
        var handled = false;
        if f.valid {
            let gid = ttf_glyph_id(f, data, cp);
            if gid > 0 {
                total_w += ttf_advance_px(f, data, gid, sz);
                handled = true;
            }
        }
        if !handled {
            if cp >= 0x2E80 { total_w += sz; } // CJK fullwidth em-square
            else if cp == ' ' { total_w += max(4, (sz * 4) / 10); }
            else { total_w += max(5, (sz * 6) / 10); }
        }
    }
    return total_w, sz;
}

fn measure_text(text: const u8[:], px_size: i64) -> i64, i64 {
    let empty_f = TtfFace { .. };
    let empty_b: u8[>..] = [];
    return measure_text_ttf(empty_f, empty_b[..], text, px_size);
}

// 5x7 crisp bitmap rows packed into 35 bits (row 0 = top 5 bits [34..30], ..., row 6 = [4..0]).
fn ascii_glyph_bits(cp: i64) -> i64 {
    if cp == 'A' { return 0x11457D145; } // 01110 / 10001 / 10001 / 11111 / 10001 / 10001 / 10001
    if cp == 'B' { return 0x3D1F11F1E; }
    if cp == 'C' { return 0x1D104105E; }
    if cp == 'D' { return 0x3D18C631E; }
    if cp == 'E' { return 0x3F087C21F; }
    if cp == 'F' { return 0x3F087C210; }
    if cp == 'G' { return 0x1D105D45E; }
    if cp == 'H' { return 0x2318FC631; }
    if cp == 'I' { return 0x1C421084E; }
    if cp == 'J' { return 0x07084254E; }
    if cp == 'K' { return 0x232970A31; }
    if cp == 'L' { return 0x21084211F; }
    if cp == 'M' { return 0x23B554631; }
    if cp == 'N' { return 0x239AD6731; }
    if cp == 'O' { return 0x1D18C630E; }
    if cp == 'P' { return 0x3D18F8410; }
    if cp == 'Q' { return 0x1D18C652D; }
    if cp == 'R' { return 0x3D18F8A31; }
    if cp == 'S' { return 0x1D103805E; }
    if cp == 'T' { return 0x3E4210842; }
    if cp == 'U' { return 0x2318C630E; }
    if cp == 'V' { return 0x2318C5444; }
    if cp == 'W' { return 0x2318C756A; }
    if cp == 'X' { return 0x231510A31; }
    if cp == 'Y' { return 0x231510844; }
    if cp == 'Z' { return 0x3E111111F; }
    if cp == '0' { return 0x1D19D730E; }
    if cp == '1' { return 0x08C21084E; }
    if cp == '2' { return 0x1D104441F; }
    if cp == '3' { return 0x1D103805E; }
    if cp == '4' { return 0x04C52FC22; }
    if cp == '5' { return 0x3F087805E; }
    if cp == '6' { return 0x1D107A30E; }
    if cp == '7' { return 0x3E1111084; }
    if cp == '8' { return 0x1D18B830E; }
    if cp == '9' { return 0x1D18BC05E; }
    if cp == 'a' { return 0x000383C4F; }
    if cp == 'b' { return 0x210BC631E; }
    if cp == 'c' { return 0x0003C210E; }
    if cp == 'd' { return 0x0213D630F; }
    if cp == 'e' { return 0x0003A3E0F; }
    if cp == 'f' { return 0x0C8474210; }
    if cp == 'g' { return 0x0003D62EE; }
    if cp == 'h' { return 0x210BC6311; }
    if cp == 'i' { return 0x08031084E; }
    if cp == 'j' { return 0x0401084AE; }
    if cp == 'k' { return 0x210958A31; }
    if cp == 'l' { return 0x18421084E; }
    if cp == 'm' { return 0x0005D7551; }
    if cp == 'n' { return 0x0005C6311; }
    if cp == 'o' { return 0x0003A318E; }
    if cp == 'p' { return 0x0005C63D0; }
    if cp == 'q' { return 0x0003D63CF; }
    if cp == 'r' { return 0x0005E2110; }
    if cp == 's' { return 0x0003E1C1E; }
    if cp == 't' { return 0x084710846; }
    if cp == 'u' { return 0x00046318F; }
    if cp == 'v' { return 0x000463154; }
    if cp == 'w' { return 0x00046355A; }
    if cp == 'x' { return 0x000454451; }
    if cp == 'y' { return 0x0004632EE; }
    if cp == 'z' { return 0x0007C221F; }
    if cp == '.' { return 0x000000084; }
    if cp == ',' { return 0x000000088; }
    if cp == ':' { return 0x004000084; }
    if cp == ';' { return 0x004000088; }
    if cp == '-' { return 0x00003C000; }
    if cp == '_' { return 0x00000001F; }
    if cp == '/' { return 0x021111108; }
    if cp == '=' { return 0x0007C03E0; }
    if cp == '+' { return 0x00423E840; }
    if cp == '%' { return 0x319111133; }
    if cp == '(' { return 0x044210824; }
    if cp == ')' { return 0x104108428; }
    if cp == '[' { return 0x1C842108E; }
    if cp == ']' { return 0x1C2108438; }
    if cp == '#' { return 0x15F555F54; }
    if cp == '!' { return 0x084210004; }
    if cp == '?' { return 0x1D1044004; }
    if cp == '*' { return 0x0053E5400; }
    if cp == '$' { return 0x08E9382EE; }
    if cp == '|' { return 0x084210844; }
    if cp == '>' { return 0x208208880; }
    if cp == '<' { return 0x022220820; }
    return 0;
}

// ASCII emergency fallback for canvases without an attached font.
fn draw_glyph_clipped(c: Canvas&, x: i64, y: i64, cp: i64, px_size: i64, color: Rgba, cx0: i64, cy0: i64, cx1: i64, cy1: i64, bold: bool = false, italic: bool = false) {
    if cp == ' ' || cp == '\t' || cp == '\n' || cp == '\r' { return; }
    let sz = clamp(px_size, 6, 144);
    let scale = max(1, sz / 9);
    let top_y = y + max(1, (sz - 7 * scale) / 2);

    if cp >= 33 && cp <= 126 {
        let bits = ascii_glyph_bits(cp);
        for row in 7 {
            let rbits = (bits >> ((6 - row) * 5)) & 31;
            for col in 5 {
                if ((rbits >> (4 - col)) & 1) != 0 {
                    let gx = x + col * scale + (if italic { (6 - row) * scale / 5 } else { 0 });
                    let gy = top_y + row * scale;
                    for dy in scale {
                        for dx in (scale + (if bold { max(1, sz / 20) } else { 0 })) {
                            let px = gx + dx;
                            let py = gy + dy;
                            if px >= cx0 && px < cx1 && py >= cy0 && py < cy1 {
                                set_pixel(c, px, py, color);
                            }
                        }
                    }
                }
            }
        }
        return;
    }

}

// Font order is significant: the first face containing the scalar wins.
fn add_fallback_font(c: Canvas&, bytes: const u8[:]) -> bool {
    let face = parse_ttf_face(bytes);
    if !face.valid { return false; }
    let start = c.font_bytes.len;
    c.font_bytes.append(bytes);
    c.fonts.push(FontRange { face: face, start: start, end: start + bytes.len });
    return true;
}

fn attach_ttf_font(c: Canvas&, ttf_bytes: const u8[:]) -> bool {
    c.fonts.clear();
    c.font_bytes.clear();
    return add_fallback_font(c, ttf_bytes);
}

fn select_glyph(c: const Canvas&, cp: i64, size: i64, preferred: i64 = -1) -> i64, i64, i64 {
    if preferred > 0 && preferred < c.fonts.len {
        let run = c.fonts[preferred];
        let data = c.font_bytes[run.start..run.end];
        let gid = ttf_glyph_id(run.face,data,cp);
        if gid > 0 && gid < run.face.num_glyphs {
            return preferred,gid,ttf_advance_px(run.face,data,gid,size);
        }
    }
    for i in c.fonts.len {
        let run = c.fonts[i];
        let data = c.font_bytes[run.start..run.end];
        let gid = ttf_glyph_id(run.face, data, cp);
        if gid > 0 && gid < run.face.num_glyphs {
            return i, gid, ttf_advance_px(run.face, data, gid, size);
        }
    }
    // A missing scalar uses the font's own .notdef, never invented strokes.
    if c.fonts.len > 0 {
        let run = c.fonts[0];
        return 0, 0, ttf_advance_px(run.face, c.font_bytes[run.start..run.end], 0, size);
    }
    let adv = if cp >= 0x2E80 { size } else if cp == ' ' { max(4, (size * 4) / 10) } else { max(6, (size * 6) / 10) };
    return -1, 0, adv;
}

// Noto Emoji's first GSUB lookup is a type 4 ligature substitution with
// format 1 coverage. Keep the subtable slice inside its declared GSUB range.
fn emoji_table(data: const u8[:]) -> i64,i64 {
    for i in min(256,be16(data,4)) {
        let record = 12+i*16;
        if be32(data,record) == 0x47535542 {
            let start = be32(data,record+8);
            let end = start+be32(data,record+12);
            if start == 0 || end > data.len { return 0,0; }
            let b = data[start..end];
            let list = be16(b,8);
            let lookup = list+be16(b,list+2);
            let sub = lookup+be16(b,lookup+6);
            let coverage = sub+be16(b,sub+2);
            let sets = be16(b,sub+4);
            if list < 10 || be16(b,list) == 0 || be16(b,lookup) != 4 || be16(b,lookup+4) != 1 ||
               be16(b,sub) != 1 || be16(b,coverage) != 1 || sets == 0 || sets != be16(b,coverage+2) ||
               sub+6+2*sets > b.len || coverage+4+2*sets > b.len { return 0,0; }
            return start+sub,end;
        }
    }
    return 0,0;
}

fn add_emoji_font(c: Canvas&, bytes: const u8[:]) -> bool {
    let sub,end = emoji_table(bytes);
    if sub == 0 || !add_fallback_font(c,bytes) { return false; }
    c.fonts[c.fonts.len-1].emoji_subtable = sub;
    c.fonts[c.fonts.len-1].emoji_end = end;
    return true;
}

fn emoji_components_fit(count: i64, available: i64, best: i64) -> bool
    ensures bounded: !result || (count >= 2 && count <= 9 && count <= available)
    ensures longer: !result || count > best
    ensures accepts: count < 2 || count > 9 || count > available || count <= best || result
{
    return count >= 2 && count <= 9 && count <= available && count > best;
}

// Match the longest supported prefix, including modifiers, flags and ZWJ.
// Bounds are for the pinned face (longest entry 9 glyphs, largest set 397).
fn emoji_match(run: FontRange, data: const u8[:], cp: i64, tail: const u8[:]) -> i64, i64 {
    let first = ttf_glyph_id(run.face,data,cp);
    if first == 0 { return 0,0; }
    let b = data[run.emoji_subtable..run.emoji_end];
    let coverage = be16(b,2)+4;
    let sets = be16(b,4);
    var lo = 0;
    var hi = sets;
    while lo < hi {
        let mid = (lo+hi)/2;
        if be16(b,coverage+2*mid) < first { lo = mid+1; } else { hi = mid; }
    }
    if lo >= sets || be16(b,coverage+2*lo) != first { return 0,0; }
    let set = be16(b,6+lo*2);
    let n = be16(b,set);
    if n == 0 || n > 397 || set+2+n*2 > b.len { return 0,0; }
    var ids: i64[9] = [0;9];
    var ends: i64[9] = [0;9];
    var available = 1;
    var scanned = 0;
    var limit = min(48,tail.len);
    while limit > 0 && limit < tail.len && (tail[limit] & 192) == 128 { limit--; }
    each_utf8(tail[..limit]) { part =>
        if available < 9 {
            scanned += 1;
            if part != 0xfe0f {
                ids[available] = ttf_glyph_id(run.face,data,part);
                ends[available] = scanned;
                available++;
            }
        }
    }
    var best = 0;
    var glyph = 0;
    for i in n {
        let lig = set+be16(b,set+2+i*2);
        let count = be16(b,lig+2);
        if emoji_components_fit(count,available,best) && lig+2+2*count <= b.len {
            var j = 1;
            while j < count && ids[j] != 0 && be16(b,lig+2+2*j) == ids[j] { j++; }
            let id = be16(b,lig);
            if j == count && id > 0 && id < run.face.num_glyphs { best = count; glyph = id; }
        }
    }
    if best == 0 { return 0,0; }
    return glyph,ends[best-1];
}

struct GlyphCursor {
    offset: i64 = 0,
    skip: i64 = 0,
    prev_cp: i64 = 0,
    prev_idx: i64 = -1,
    prev_gid: i64 = 0,
}

// OpenType Coverage Table (Format 1 & Format 2) binary-search lookup.
fn gpos_coverage_index(b: const u8[:], cov_off: i64, gid: i64) -> i64 {
    if cov_off < 0 || cov_off + 4 > b.len || gid <= 0 { return -1; }
    let fmt = be16(b, cov_off);
    let cnt = be16(b, cov_off + 2);
    if fmt == 1 && cov_off + 4 + cnt * 2 <= b.len {
        var lo = 0; var hi = cnt - 1;
        while lo <= hi {
            let mid = (lo + hi) / 2;
            let g = be16(b, cov_off + 4 + mid * 2);
            if g < gid { lo = mid + 1; }
            else if g > gid { hi = mid - 1; }
            else { return mid; }
        }
    } else if fmt == 2 && cov_off + 4 + cnt * 6 <= b.len {
        var lo = 0; var hi = cnt - 1;
        while lo <= hi {
            let mid = (lo + hi) / 2;
            let roff = cov_off + 4 + mid * 6;
            let sg = be16(b, roff);
            let eg = be16(b, roff + 2);
            if gid < sg { hi = mid - 1; }
            else if gid > eg { lo = mid + 1; }
            else { return be16(b, roff + 4) + (gid - sg); }
        }
    }
    return -1;
}

fn gpos_value_record_size(vf: i64) -> i64 {
    var n = 0;
    for bit in 8 { if (vf & (1 << bit)) != 0 { n += 2; } }
    return n;
}

// Pure-K OpenType GPOS Lookup Type 2 (PairPos Format 1) XAdvance kerning adjustment.
fn gpos_pair_xadv_px(f: TtfFace, data: const u8[:], left_gid: i64, right_gid: i64, px_size: i64) -> i64 {
    if !f.valid || f.gpos_off < 0 || f.gpos_len < 12 || f.units_per_em <= 0 { return 0; }
    if left_gid <= 0 || right_gid <= 0 || left_gid > 65535 || right_gid > 65535 { return 0; }
    let end = min(data.len, f.gpos_off + f.gpos_len);
    if f.gpos_off + 12 > end { return 0; }
    let b = data[f.gpos_off..end];
    let list_off = be16(b, 8);
    if list_off < 10 || list_off + 2 > b.len { return 0; }
    let n_lookups = min(be16(b, list_off), 16);
    for li in n_lookups {
        if list_off + 2 + (li + 1) * 2 > b.len { break; }
        let l_off = list_off + be16(b, list_off + 2 + li * 2);
        if l_off + 6 > b.len { continue; }
        if be16(b, l_off) != 2 { continue; } // LookupType 2 = Pair Adjustment
        let n_sub = min(be16(b, l_off + 4), 8);
        for si in n_sub {
            if l_off + 6 + (si + 1) * 2 > b.len { break; }
            let s_off = l_off + be16(b, l_off + 6 + si * 2);
            if s_off + 10 > b.len { continue; }
            if be16(b, s_off) != 1 { continue; } // PairPosFormat 1
            let cov_idx = gpos_coverage_index(b, s_off + be16(b, s_off + 2), left_gid);
            if cov_idx < 0 { continue; }
            let vf1 = be16(b, s_off + 4);
            let vf2 = be16(b, s_off + 6);
            if (vf1 & 4) == 0 { continue; } // need XAdvance in ValueRecord1
            let ps_cnt = be16(b, s_off + 8);
            if cov_idx >= ps_cnt || s_off + 10 + (cov_idx + 1) * 2 > b.len { continue; }
            let ps_off = s_off + be16(b, s_off + 10 + cov_idx * 2);
            if ps_off + 2 > b.len { continue; }
            let pv_cnt = be16(b, ps_off);
            let rec_sz = 2 + gpos_value_record_size(vf1) + gpos_value_record_size(vf2);
            if pv_cnt <= 0 || ps_off + 2 + pv_cnt * rec_sz > b.len { continue; }
            let xadv_off = 2 + (if (vf1 & 1) != 0 { 2 } else { 0 }) + (if (vf1 & 2) != 0 { 2 } else { 0 });
            var lo = 0; var hi = pv_cnt - 1;
            while lo <= hi {
                let mid = (lo + hi) / 2;
                let roff = ps_off + 2 + mid * rec_sz;
                let g2 = be16(b, roff);
                if g2 < right_gid { lo = mid + 1; }
                else if g2 > right_gid { hi = mid - 1; }
                else {
                    let val = be16_signed(b, roff + xadv_off);
                    if val == 0 { return 0; }
                    let half = f.units_per_em / 2;
                    return if val < 0 { (val * px_size - half) / f.units_per_em }
                           else { (val * px_size + half) / f.units_per_em };
                }
            }
        }
    }
    return 0;
}

fn glyph_pair_adjust(c: const Canvas&, cursor: GlyphCursor, idx: i64, gid: i64, cp: i64, px_size: i64) -> i64 {
    var adj = cjk_punct_compress_px(cursor.prev_cp, cp, px_size);
    if idx >= 0 && idx == cursor.prev_idx && idx < c.fonts.len && cursor.prev_gid > 0 && gid > 0 {
        let run = c.fonts[idx];
        var kpx = 0;
        if run.face.kern_off >= 0 {
            kpx = ttf_kern_px(run.face, c.font_bytes[run.start..run.end], cursor.prev_gid, gid, px_size);
        }
        if kpx == 0 && run.face.gpos_off >= 0 {
            kpx = gpos_pair_xadv_px(run.face, c.font_bytes[run.start..run.end], cursor.prev_gid, gid, px_size);
        }
        adj += kpx;
    }
    return adj;
}

fn next_glyph(c: const Canvas&, text: const u8[:], cp: i64, size: i64, cursor: GlyphCursor&, preferred: i64 = -1) -> i64,i64,i64 {
    cursor.offset += if cp < 128 { 1 } else if cp < 2048 { 2 } else if cp < 65536 { 3 } else { 4 };
    if cursor.skip > 0 { cursor.skip--; return -1,0,0; }
    if cp == 0x200d || cp == 0xfe0f || cp == 0xfe0e { return -1,0,0; }
    if cursor.offset < text.len && text[cursor.offset] >= 128 &&
       ((cp >= 0x2000 && cp <= 0x2bff) || (cp >= 0x1f000 && cp <= 0x1faff) || cp == '#' || cp == '*' || (cp >= '0' && cp <= '9')) {
        for i in c.fonts.len {
            let run = c.fonts[i];
            if run.emoji_subtable > 0 {
                let data = c.font_bytes[run.start..run.end];
                let gid,skip = emoji_match(run,data,cp,text[cursor.offset..]);
                if gid > 0 {
                    cursor.skip = skip;
                    return i,gid,ttf_advance_px(run.face,data,gid,size);
                }
            }
        }
    }
    return select_glyph(c,cp,size,preferred);
}

fn measure_canvas_text(c: const Canvas&, text: const u8[:], px_size: i64, preferred: i64 = -1) -> i64 {
    if !policy::font_size_px_ok(px_size) { return 0; }
    var width = 0;
    var cursor = GlyphCursor { .. };
    each_utf8(text) { cp =>
        let idx, gid, adv = next_glyph(c,text,cp,px_size,cursor,preferred);
        if adv > 0 {
            width += glyph_pair_adjust(c, cursor, idx, gid, cp, px_size);
            cursor.prev_cp = cp;
            cursor.prev_idx = idx;
            cursor.prev_gid = gid;
        }
        width += adv;
    }
    return max(0, width);
}

fn draw_font_glyph(c: Canvas&, index: i64, gid: i64, x: i64, y: i64,
                   size: i64, color: Rgba, x0: i64, y0: i64, x1: i64, y1: i64,
                   bold: bool = false, italic: bool = false) -> bool {
    var edges: OutlineEdge[>..] = [];
    if !glyph_outline(c,index,gid,x,y,size,bold,italic,edges) { return false; }
    return paint_outline(c, edges[..], color, x0, y0, x1, y1);
}

fn glyph_outline(c: const Canvas&, index: i64, gid: i64, x: i64, y: i64,
                 size: i64, bold: bool, italic: bool, edges: OutlineEdge[>..]&) -> bool {
    if index < 0 || index >= c.fonts.len { return false; }
    let run = c.fonts[index];
    let face = run.face;
    let primary = c.fonts[0].face;
    let scale = (size as f64) / face.units_per_em;
    let baseline = y + (primary.ascent * size as f64) / primary.units_per_em;
    {
        let data = c.font_bytes[run.start..run.end];
        if face.cff_off >= 0 {
            let b = data[face.cff_off..face.cff_off+face.cff_len];
            var font = CffFont { .. };
            if !cff_font(b, face.num_glyphs, font) { return false; }
            if !decode_cff_edges(b, font, gid, x, baseline, scale, edges) { return false; }
        } else if !decode_ttf_edges(face, data, gid, x, baseline, scale, edges) { return false; }
    }
    // Synthesize missing style variants from the original vector contours.
    // Shear about the baseline and merge a second horizontally displaced
    // outline in one nonzero-winding pass, preserving the face's advances.
    if italic || bold {
        let count = edges.len;
        let weight = (size as f64) * 0.045;
        for i in count {
            var e = edges[i];
            if italic {
                e.x0 += (baseline - e.y0) * 0.2;
                e.x1 += (baseline - e.y1) * 0.2;
                edges[i] = e;
            }
            if bold {
                e.x0 += weight;
                e.x1 += weight;
                edges.push(e);
            }
        }
    }
    return true;
}

// Centre the rendered ink, including bearings, fallback glyphs and descenders.
// A small coverage mask lets the bitmap and vector paths share the same bounds
// without copying the font collection or rasterizing each outline twice.
fn button_text(c: Canvas&, x: i64, y: i64, w: i64, h: i64, text: const u8[:],
               size: i64, color: Rgba, bold: bool = false, italic: bool = false,
               icon_space: i64 = 0) -> i64 {
    let d = c.dpr;
    if w <= 0 || h <= 0 || text.len == 0 || !policy::font_size_px_ok(size) ||
       x+w <= 0 || y+h <= 0 || x*d >= c.width || y*d >= c.height { return 0; }
    let room = w-icon_space;
    if room <= 0 { return 0; }
    var px = size;
    var width = measure_canvas_text(c,text,px);
    while width > room && px > 9 {
        px--;
        width = measure_canvas_text(c,text,px);
    }
    let em_px = px*d;
    let mw = min(4096,min(room,width)*d+2*em_px);
    let mh = 3*em_px;
    var mask = Canvas { .. };
    if !init(mask,mw,mh,hex(0)) { return 0; }
    let white = hex(0xffffff);
    var pen = em_px;
    var cursor = GlyphCursor { .. };
    each_utf8(text) { cp =>
        if pen < mw-em_px {
            let index,gid,advance = next_glyph(c,text,cp,px,cursor);
            if advance > 0 {
                if index >= 0 {
                    var edges: OutlineEdge[>..] = [];
                    if glyph_outline(c,index,gid,pen,em_px,em_px,bold,italic,edges) {
                        let _ = paint_outline(mask,edges[..],white,0,0,mw,mh);
                    }
                } else {
                    draw_glyph_clipped(mask,pen,em_px,cp,em_px,white,0,0,mw,mh,bold,italic);
                }
                pen += advance*d;
            }
        }
    }
    var left = mw;
    var right = 0;
    var top = mh;
    var bottom = 0;
    for row in mh {
        let start = row*mask.stride+1;
        for col in mw {
            if mask.pixels[start+col*4] == 0 { continue; }
            left = min(left,col);
            right = max(right,col+1);
            top = min(top,row);
            bottom = max(bottom,row+1);
        }
    }
    if right <= left { return 0; }
    let gap = (room*d-(right-left))/2;
    let dx = (x+icon_space)*d+gap-left;
    let dy = y*d+(h*d-(bottom-top))/2-top;
    var row = max(top,y*d-dy);
    while row < min(bottom,(y+h)*d-dy) {
        let start = row*mask.stride+1;
        var col = max(left,(x+icon_space)*d-dx);
        while col < min(right,(x+w)*d-dx) {
            let alpha = mask.pixels[start+col*4];
            if alpha > 0 { paint_edge(c,dx+col,dy+row,color,alpha / 255.0); }
            col++;
        }
        row++;
    }
    // Return the logical left margin for a caller drawing a leading icon.
    return max(0,(gap+d/2)/d);
}

// Draw UTF-8 text clipped to [cx0, cx1) x [cy0, cy1).
fn draw_text_clipped(
    c: Canvas&,
    x: i64,
    y: i64,
    text: const u8[:],
    px_size: i64,
    color: Rgba,
    cx0: i64,
    cy0: i64,
    cx1: i64,
    cy1: i64,
    bold: bool = false,
    italic: bool = false,
    preferred: i64 = -1
) -> i64 {
    if !policy::font_size_px_ok(px_size) { return 0; }
    let ax0 = max(0, cx0);
    let ay0 = max(0, cy0);
    let d = c.dpr;
    let ax1 = min(c.width / d, cx1);
    let ay1 = min(c.height / d, cy1);
    if ax0 >= ax1 || ay0 >= ay1 { return 0; }
    var cur_x = x;
    var cursor = GlyphCursor { .. };
    each_utf8(text) { cp =>
        if cur_x < ax1 {
            let idx, gid, advance = next_glyph(c,text,cp,px_size,cursor,preferred);
            if advance > 0 {
                cur_x += glyph_pair_adjust(c, cursor, idx, gid, cp, px_size);
                cursor.prev_cp = cp;
                cursor.prev_idx = idx;
                cursor.prev_gid = gid;
            }
            if advance > 0 && cur_x + advance > ax0 {
                if idx >= 0 {
                    let _ = draw_font_glyph(c, idx, gid, cur_x*d, y*d, px_size*d, color, ax0*d, ay0*d, ax1*d, ay1*d, bold, italic);
                } else {
                    draw_glyph_clipped(c, cur_x*d, y*d, cp, px_size*d, color, ax0*d, ay0*d, ax1*d, ay1*d, bold, italic);
                }
            }
            cur_x += advance;
        }
    }
    return cur_x - x;
}

fn draw_text(c: Canvas&, x: i64, y: i64, text: const u8[:], px_size: i64, color: Rgba) -> i64 {
    return draw_text_clipped(c, x, y, text, px_size, color, 0, 0, c.width, c.height);
}

// Crisp vector icons for Office Ribbon & PDF Toolbar
const ICON_BOLD: i64 = 1;
const ICON_ITALIC: i64 = 2;
const ICON_UNDERLINE: i64 = 3;
const ICON_UNDO: i64 = 4;
const ICON_REDO: i64 = 5;
const ICON_SAVE: i64 = 6;
const ICON_SEARCH: i64 = 7;
const ICON_TABLE: i64 = 8;
const ICON_PLAY: i64 = 9;
const ICON_HIGHLIGHT: i64 = 10;
const ICON_COMMENT: i64 = 11;
const ICON_AI_SPARKLE: i64 = 12;
const ICON_PASTE: i64 = 13;
const ICON_CUT: i64 = 14;
const ICON_COPY: i64 = 15;
const ICON_FORMAT_PAINTER: i64 = 16;
const ICON_STRIKETHROUGH: i64 = 17;
const ICON_FONT_COLOR: i64 = 18;
const ICON_FILL_COLOR: i64 = 19;
const ICON_BORDERS: i64 = 20;
const ICON_MERGE_CENTER: i64 = 21;
const ICON_TEXT_DIR: i64 = 22;
const ICON_BULLETS: i64 = 23;
const ICON_NUMBERING: i64 = 24;
const ICON_TEXT_HIGHLIGHT: i64 = 25;

fn draw_icon(c: Canvas&, kind: i64, x: i64, y: i64, size: i64, color: Rgba) {
    let s = clamp(size, 8, 32);
    if kind == ICON_BOLD {
        button_text(c,x,y,s,s,"B",s,color,true,false);
    } else if kind == ICON_ITALIC {
        button_text(c,x,y,s,s,"I",s,color,false,true);
    } else if kind == ICON_UNDERLINE {
        button_text(c,x,y,s,s-2,"U",max(8,s-2),color);
        fill_rect(c, x + 2, y + s - 1, s - 4, 1, color);
    } else if kind == ICON_UNDO || kind == ICON_REDO {
        // End the straight strokes at the tangent of the return arc.
        let mid = y + s / 2 - 1;
        let redo = kind == ICON_REDO;
        let tip = if redo { x+s-3 } else { x+2 };
        let back = if redo { x+4 } else { x+s-5 };
        let head = if redo { tip-3 } else { tip+3 };
        draw_line(c,tip,mid,back,mid,color);
        draw_line(c,tip,mid,head,mid-3,color);
        draw_line(c,tip,mid,head,mid+3,color);
        draw_line(c,back,mid+5,head,mid+5,color);
        draw_ring(c,if redo { x+1 } else { x+s-7 },mid,6,color,if redo { -1 } else { 1 });
    } else if kind == ICON_SAVE {
        stroke_rect(c, x + 2, y + 2, s - 4, s - 4, 1, color);
        fill_rect(c, x + 4, y + 2, s - 8, 4, color);
        stroke_rect(c, x + 4, y + s - 6, s - 8, 4, 1, color);
    } else if kind == ICON_SEARCH {
        let r = max(4, s - 6);
        draw_ring(c, x + 1, y + 1, r, color);
        draw_line(c, x + r, y + r, x + s - 2, y + s - 2, color);
        draw_line(c, x + r - 1, y + r, x + s - 3, y + s - 2, color);
    } else if kind == ICON_TABLE {
        stroke_rect(c, x + 1, y + 2, s - 2, s - 4, 1, color);
        fill_rect(c, x + 1, y + s / 2, s - 2, 1, color);
        fill_rect(c, x + s / 2, y + 2, 1, s - 4, color);
    } else if kind == ICON_PLAY {
        draw_line(c, x + 3, y + 2, x + 3, y + s - 3, color);
        draw_line(c, x + 3, y + 2, x + s - 3, y + s / 2, color);
        draw_line(c, x + 3, y + s - 3, x + s - 3, y + s / 2, color);
    } else if kind == ICON_HIGHLIGHT {
        fill_rect(c, x + 2, y + s - 3, s - 4, 2, hex(0xF59E0B));
        draw_line(c, x + 3, y + s - 5, x + s - 4, y + 2, color);
        draw_line(c, x + 6, y + s - 5, x + s - 1, y + 4, color);
        draw_line(c, x + 3, y + s - 5, x + 6, y + s - 5, color);
    } else if kind == ICON_COMMENT {
        stroke_rect(c, x + 2, y + 2, s - 4, s - 6, 1, color);
        draw_line(c, x + 4, y + s - 4, x + 3, y + s - 2, color);
    } else if kind == ICON_AI_SPARKLE {
        let m = s / 2;
        draw_line(c, x + m, y + 1, x + m, y + s - 2, color);
        draw_line(c, x + 1, y + m, x + s - 2, y + m, color);
        draw_line(c, x + 3, y + 3, x + s - 4, y + s - 4, color);
    } else if kind == ICON_PASTE {
        // Clipboard frame + top clip + two content lines
        stroke_rect(c, x + 2, y + 3, s - 4, s - 4, 1, color);
        fill_rect(c, x + 4, y + 1, s - 8, 3, color);
        fill_rect(c, x + 4, y + 7, s - 8, 1, color);
        fill_rect(c, x + 4, y + 10, max(2, s - 10), 1, color);
    } else if kind == ICON_CUT {
        // Scissors: two handle loops on left + crossing blades to right
        stroke_rect(c, x + 1, y + 1, 5, 5, 1, color);
        stroke_rect(c, x + 1, y + s - 6, 5, 5, 1, color);
        draw_line(c, x + 5, y + 4, x + s - 2, y + s - 3, color);
        draw_line(c, x + 5, y + s - 4, x + s - 2, y + 2, color);
    } else if kind == ICON_COPY {
        // Two overlapping document sheets
        stroke_rect(c, x + 1, y + 1, s - 5, s - 5, 1, color);
        stroke_rect(c, x + 4, y + 4, s - 5, s - 5, 1, color);
        fill_rect(c, x + 6, y + 7, max(2, s - 9), 1, color);
        fill_rect(c, x + 6, y + 10, max(2, s - 10), 1, color);
    } else if kind == ICON_FORMAT_PAINTER {
        // Paintbrush: angled handle + brush ferrule + bristles
        stroke_rect(c, x + 3, y + 1, s - 6, 5, 1, color);
        fill_rect(c, x + 4, y + 6, s - 8, 2, color);
        let mid = x + s / 2;
        fill_rect(c, mid - 1, y + 8, 2, max(3, s - 9), color);
        draw_line(c, x + 4, y + 2, x + 4, y + 4, color);
        draw_line(c, x + s - 5, y + 2, x + s - 5, y + 4, color);
    } else if kind == ICON_STRIKETHROUGH {
        button_text(c,x,y,s,s,"S",max(8,s-1),color);
        fill_rect(c, x + 1, y + s / 2 + 1, s - 2, 1, color);
    } else if kind == ICON_FONT_COLOR {
        button_text(c,x,y,s,s-2,"A",max(8,s-2),color);
        fill_rect(c, x + 1, y + s - 2, s - 2, 2, hex(0xDC2626));
    } else if kind == ICON_FILL_COLOR {
        // Paint bucket + paint drop + color bar underneath
        draw_line(c, x + 2, y + 5, x + 7, y + 1, color);
        draw_line(c, x + 7, y + 1, x + 11, y + 5, color);
        draw_line(c, x + 11, y + 5, x + 6, y + 9, color);
        draw_line(c, x + 6, y + 9, x + 2, y + 5, color);
        fill_rect(c, x + 11, y + 6, 2, 3, hex(0xF59E0B));
        fill_rect(c, x + 1, y + s - 2, s - 2, 2, hex(0xF59E0B));
    } else if kind == ICON_BORDERS {
        // Outer grid frame + subtle interior crosshairs
        stroke_rect(c, x + 1, y + 1, s - 2, s - 2, 1, color);
        let mid_x = x + s / 2;
        let mid_y = y + s / 2;
        for step in 3 {
            fill_rect(c, x + 3 + step * 3, mid_y, 2, 1, color);
            fill_rect(c, mid_x, y + 3 + step * 3, 1, 2, color);
        }
    } else if kind == ICON_MERGE_CENTER {
        // Wide cell frame with inward merge arrows -> <-
        stroke_rect(c, x + 1, y + 2, s - 2, s - 4, 1, color);
        let mid = y + s / 2;
        draw_line(c, x + 2, mid, x + 5, mid, color);
        draw_line(c, x + 4, mid - 2, x + 6, mid, color);
        draw_line(c, x + 4, mid + 2, x + 6, mid, color);
        draw_line(c, x + s - 3, mid, x + s - 6, mid, color);
        draw_line(c, x + s - 5, mid - 2, x + s - 7, mid, color);
        draw_line(c, x + s - 5, mid + 2, x + s - 7, mid, color);
    } else if kind == ICON_TEXT_DIR {
        // Diagonal arrow + "a" indicating text orientation
        draw_text_clipped(c, x + 1, y - 1, "a", max(8, s - 3), color, 0, 0, c.width, c.height);
        draw_line(c, x + 3, y + s - 2, x + s - 2, y + 3, color);
        draw_line(c, x + s - 5, y + 3, x + s - 2, y + 3, color);
        draw_line(c, x + s - 2, y + 3, x + s - 2, y + 6, color);
    } else if kind == ICON_BULLETS {
        for i in 3 {
            let ry = y + 2 + i * 4;
            fill_rect(c, x + 1, ry, 2, 2, color);
            fill_rect(c, x + 5, ry, s - 6, 1, color);
        }
    } else if kind == ICON_NUMBERING {
        draw_text_clipped(c, x, y, "1", 8, color, 0, 0, c.width, c.height);
        fill_rect(c, x + 6, y + 3, s - 7, 1, color);
        draw_text_clipped(c, x, y + 6, "2", 8, color, 0, 0, c.width, c.height);
        fill_rect(c, x + 6, y + 9, s - 7, 1, color);
    } else if kind == ICON_TEXT_HIGHLIGHT {
        button_text(c,x,y,s,s-2,"ab",max(7,s-4),color);
        fill_rect(c, x + 1, y + s - 3, s - 2, 3, hex(0xFACC15));
    }
}
