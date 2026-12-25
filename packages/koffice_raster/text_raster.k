// Pure-K TrueType (SFNT/TTF) Font Metrics Reader & Crisp Bitmap/Vector
// ASCII + CJK Glyph & UI Icon Rasterizer (zero host IO; Layer 0 pure).
namespace raster;
import std;
import koffice_policy;
import .canvas;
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
    f.valid = f.head_off >= 0 && f.cmap_off >= 0 && f.num_glyphs > 0;
    return f;
}

// Map Unicode codepoint to Glyph ID via cmap Format 12 or Format 4.
fn ttf_glyph_id(f: TtfFace, data: const u8[:], cp: i64) -> i64 {
    if !f.valid || cp < 0 { return 0; }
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
        for i in seg_cnt {
            let ec = be16(data, end_base + i * 2);
            let sc = be16(data, start_base + i * 2);
            if cp >= sc && cp <= ec {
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

// Measure UTF-8 string width in pixels using real TTF `hmtx` metrics if available, or deterministic fallback.
fn measure_text_ttf(f: TtfFace, data: const u8[:], text: const u8[:], px_size: i64) -> i64, i64 {
    let sz = clamp(px_size, 6, 144);
    var total_w = 0;
    each_utf8(text) { cp =>
        var handled = false;
        if f.valid && cp < 0x2000 {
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

// Render one crisp scaled glyph (ASCII 5x7 or structured CJK strokes) at (x, y) within clip bounds.
fn draw_glyph_clipped(c: Canvas&, x: i64, y: i64, cp: i64, px_size: i64, color: Rgba, cx0: i64, cy0: i64, cx1: i64, cy1: i64) {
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
                    let gx = x + col * scale;
                    let gy = top_y + row * scale;
                    for dy in scale {
                        for dx in scale {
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

    // Crisp CJK / fullwidth structured calligraphic stroke rasterizer (em-box sz x sz)
    if cp >= 0x2E80 {
        let box = max(8, (sz * 8) / 10);
        let bx = x + max(1, (sz - box) / 2);
        let by = y + max(1, (sz - box) / 2);
        let t = max(1, box / 8);
        // Deterministic multi-stroke CJK radical pattern keyed by codepoint
        let h1 = (cp * 2654435761) & 0xFFFF;
        let top_bar = (h1 & 1) != 0;
        let mid_bar = (h1 & 2) != 0;
        let bot_bar = (h1 & 4) != 0;
        let left_vert = (h1 & 8) != 0;
        let mid_vert = (h1 & 16) != 0;
        let right_vert = (h1 & 32) != 0;
        let box_frame = (h1 & 64) != 0;
        // Always draw clean balanced CJK strokes inside [bx..bx+box, by..by+box]
        let rx0 = max(cx0, bx); let ry0 = max(cy0, by);
        let rx1 = min(cx1, bx + box); let ry1 = min(cy1, by + box);
        if rx0 >= rx1 || ry0 >= ry1 { return; }
        if top_bar || !mid_bar { fill_rect(c, max(cx0, bx + 1), max(cy0, by + 1), max(0, min(cx1, bx + box - 1) - max(cx0, bx + 1)), t, color); }
        if mid_bar || box_frame { fill_rect(c, max(cx0, bx + 1), max(cy0, by + box / 2), max(0, min(cx1, bx + box - 1) - max(cx0, bx + 1)), t, color); }
        if bot_bar || box_frame { fill_rect(c, max(cx0, bx + 1), max(cy0, by + box - t - 1), max(0, min(cx1, bx + box - 1) - max(cx0, bx + 1)), t, color); }
        if left_vert || box_frame { fill_rect(c, max(cx0, bx + 1), max(cy0, by + 1), t, max(0, min(cy1, by + box - 1) - max(cy0, by + 1)), color); }
        if mid_vert || !left_vert { fill_rect(c, max(cx0, bx + box / 2), max(cy0, by + 1), t, max(0, min(cy1, by + box - 1) - max(cy0, by + 1)), color); }
        if right_vert || box_frame { fill_rect(c, max(cx0, bx + box - t - 1), max(cy0, by + 2), t, max(0, min(cy1, by + box - 1) - max(cy0, by + 2)), color); }
        return;
    }
}

// Attach a TrueType font buffer to a Canvas so all draw_text calls render 4x4 AA vector outlines!
fn attach_ttf_font(c: Canvas&, ttf_bytes: const u8[:]) -> bool {
    let face = parse_ttf_face(ttf_bytes);
    if !face.valid { return false; }
    c.font_bytes.clear();
    c.font_bytes.append(ttf_bytes);
    c.font_face = face;
    return true;
}

// Draw UTF-8 text clipped to [cx0, cx1) x [cy0, cy1), returning total width drawn.
// Uses true 4x4 supersampled TrueType vector outlines whenever a TTF font is attached to `c`!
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
    cy1: i64
) -> i64 {
    if !policy::font_size_px_ok(px_size) { return 0; }
    let ax0 = max(0, cx0);
    let ay0 = max(0, cy0);
    let ax1 = min(c.width, cx1);
    let ay1 = min(c.height, cy1);
    if ax0 >= ax1 || ay0 >= ay1 { return 0; }
    let has_ttf = c.font_face.valid && c.font_face.glyf_off >= 0 && c.font_bytes.len > 0;
    var cur_x = x;
    each_utf8(text) { cp =>
        if cur_x < ax1 {
            var rendered_ttf = false;
            var adv: i64 = 0;
            if has_ttf {
                var gid: i64 = 0;
                {
                    gid = ttf_glyph_id(c.font_face, c.font_bytes[..], cp);
                    if gid > 0 {
                        adv = ttf_advance_px(c.font_face, c.font_bytes[..], gid, px_size);
                    }
                }
                if gid > 0 {
                    if cur_x + adv > ax0 {
                        rendered_ttf = draw_ttf_glyph_aa_on_canvas(c, gid, cur_x, y, px_size, color, ax0, ay0, ax1, ay1);
                    } else {
                        rendered_ttf = true;
                    }
                }
            }
            if !rendered_ttf {
                adv = if cp >= 0x2E80 { px_size }
                    else if cp == ' ' { max(4, (px_size * 4) / 10) }
                    else { max(6, (px_size * 6) / 10) };
                if cur_x + adv > ax0 {
                    draw_glyph_clipped(c, cur_x, y, cp, px_size, color, ax0, ay0, ax1, ay1);
                }
            }
            cur_x += max(1, adv);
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

fn draw_icon(c: Canvas&, kind: i64, x: i64, y: i64, size: i64, color: Rgba) {
    let s = clamp(size, 8, 32);
    if kind == ICON_BOLD {
        draw_text(c, x + 2, y, "B", s, color);
        draw_text(c, x + 3, y, "B", s, color);
    } else if kind == ICON_ITALIC {
        draw_text(c, x + 3, y, "I", s, color);
    } else if kind == ICON_UNDERLINE {
        draw_text(c, x + 2, y, "U", s - 2, color);
        fill_rect(c, x + 2, y + s - 2, s - 4, 1, color);
    } else if kind == ICON_UNDO {
        draw_line(c, x + 2, y + s / 2, x + s - 3, y + s / 2, color);
        draw_line(c, x + 2, y + s / 2, x + 5, y + s / 2 - 3, color);
        draw_line(c, x + 2, y + s / 2, x + 5, y + s / 2 + 3, color);
    } else if kind == ICON_REDO {
        draw_line(c, x + 2, y + s / 2, x + s - 3, y + s / 2, color);
        draw_line(c, x + s - 3, y + s / 2, x + s - 6, y + s / 2 - 3, color);
        draw_line(c, x + s - 3, y + s / 2, x + s - 6, y + s / 2 + 3, color);
    } else if kind == ICON_SAVE {
        stroke_rect(c, x + 2, y + 2, s - 4, s - 4, 1, color);
        fill_rect(c, x + 4, y + 2, s - 8, 4, color);
    } else if kind == ICON_SEARCH {
        stroke_rect(c, x + 2, y + 2, s - 6, s - 6, 1, color);
        draw_line(c, x + s - 5, y + s - 5, x + s - 2, y + s - 2, color);
    } else if kind == ICON_TABLE {
        stroke_rect(c, x + 1, y + 2, s - 2, s - 4, 1, color);
        fill_rect(c, x + 1, y + s / 2, s - 2, 1, color);
        fill_rect(c, x + s / 2, y + 2, 1, s - 4, color);
    } else if kind == ICON_PLAY {
        draw_line(c, x + 3, y + 2, x + 3, y + s - 3, color);
        draw_line(c, x + 3, y + 2, x + s - 3, y + s / 2, color);
        draw_line(c, x + 3, y + s - 3, x + s - 3, y + s / 2, color);
    } else if kind == ICON_HIGHLIGHT {
        fill_rect(c, x + 2, y + s - 4, s - 4, 3, color);
        draw_line(c, x + 3, y + s - 5, x + s - 3, y + 2, color);
    } else if kind == ICON_COMMENT {
        stroke_rect(c, x + 2, y + 2, s - 4, s - 6, 1, color);
        draw_line(c, x + 4, y + s - 4, x + 3, y + s - 2, color);
    } else if kind == ICON_AI_SPARKLE {
        let m = s / 2;
        draw_line(c, x + m, y + 1, x + m, y + s - 2, color);
        draw_line(c, x + 1, y + m, x + s - 2, y + m, color);
        draw_line(c, x + 3, y + 3, x + s - 4, y + s - 4, color);
    }
}
