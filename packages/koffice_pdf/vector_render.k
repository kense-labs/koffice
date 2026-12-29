// Pure-K PDF Content Stream Interpreter (Vector Paths + Positioned Text Runs).
// Parses PDF operators: q/Q, cm, rg/RG, w, m, l, re, f/f*/B, S/s, BT/ET, Tf, Td/TD/Tm/T*,
// literal (...) Tj, array [(...) -20 (...)] TJ, and hex string <4B4F...> Tj.
// Produces pure PdfDrawCmd records for Layer 4 pdf_surface.k to paint onto raster::Canvas.
namespace pdf;
import std;
import math;
import koffice_policy;
import .cmap;

const DRAW_FILL_RECT: i64 = 1;
const DRAW_STROKE_RECT: i64 = 2;
const DRAW_LINE: i64 = 3;
const DRAW_TEXT: i64 = 4;
const DRAW_IMAGE: i64 = 5;

struct PdfXObjectRef {
    name: u8[..32] = "",
    image_index: i64 = -1,
}

const NO_XOBJECTS: PdfXObjectRef[0] = [];

struct PdfDrawCmd {
    page_index: i64 = 0,
    kind: i64 = DRAW_TEXT,
    x: f64 = 0.0,      // PDF user-space points (origin bottom-left)
    y: f64 = 0.0,
    w: f64 = 0.0,      // width (rect) or x2 (line)
    h: f64 = 0.0,      // height (rect) or y2 (line)
    font_pt: f64 = 12.0,
    stroke_pt: f64 = 1.0,
    color_rgb: u32 = 0x111111,
    search_off: i64 = 0,
    text_off: i64 = 0,
    text_len: i64 = 0,
    image_index: i64 = -1,
    bold: bool = false,
}

struct PdfGState {
    a: f64 = 1.0, b: f64 = 0.0, c: f64 = 0.0, d: f64 = 1.0, e: f64 = 0.0, f: f64 = 0.0,
    fill_rgb: u32 = 0x111111,
    stroke_rgb: u32 = 0x111111,
    line_width: f64 = 1.0,
    clip_active: bool = false,
    clip_x0: f64 = 0.0,
    clip_y0: f64 = 0.0,
    clip_x1: f64 = 10000.0,
    clip_y1: f64 = 10000.0,
}

fn pdf_byte_channel(value: i64) -> i64
    ensures byte_range: result >= 0 && result <= 255
    ensures unchanged: value < 0 || value > 255 || result == value
    ensures saturates: (value >= 0 || result == 0) && (value <= 255 || result == 255)
{
    if value < 0 { return 0; }
    if value > 255 { return 255; }
    return value;
}

fn pdf_rgb_from_floats(r: f64, g: f64, b: f64) -> u32 {
    let ri = pdf_byte_channel(trunc(clamp(r,-1.0,2.0) * 255.0 + 0.5) as i64) as u32;
    let gi = pdf_byte_channel(trunc(clamp(g,-1.0,2.0) * 255.0 + 0.5) as i64) as u32;
    let bi = pdf_byte_channel(trunc(clamp(b,-1.0,2.0) * 255.0 + 0.5) as i64) as u32;
    return (ri << 16) | (gi << 8) | bi;
}

fn pdf_parse_num(s: const u8[:]) -> f64, bool {
    if s.len == 0 { return 0.0, false; }
    var pos = 0;
    var neg = false;
    if s[pos] == '-' { neg = true; pos++; }
    else if s[pos] == '+' { pos++; }
    if pos >= s.len { return 0.0, false; }
    var val: f64 = 0.0;
    var frac: f64 = 1.0;
    var dot = false;
    var digits = 0;
    while pos < s.len {
        let ch = s[pos];
        if ch >= '0' && ch <= '9' {
            let d: f64 = ch - '0';
            if !dot { val = val * 10.0 + d; }
            else { frac *= 0.1; val += d * frac; }
            digits++;
        } else if ch == '.' && !dot {
            dot = true;
        } else {
            return 0.0, false;
        }
        pos++;
    }
    if digits == 0 { return 0.0, false; }
    return if neg { -val } else { val }, true;
}

fn hex_nibble(ch: u8) -> i64 {
    if ch >= '0' && ch <= '9' { return ch - '0'; }
    if ch >= 'a' && ch <= 'f' { return 10 + (ch - 'a'); }
    if ch >= 'A' && ch <= 'F' { return 10 + (ch - 'A'); }
    return -1;
}

fn decode_pdf_hex_string(hex_s: const u8[:], out: u8[>..]&) {
    var hi = -1;
    for ch in hex_s {
        let nib = hex_nibble(ch);
        if nib < 0 { continue; }
        if hi < 0 { hi = nib; }
        else {
            out.push(((hi << 4) | nib) as! u8);
            hi = -1;
        }
    }
    if hi >= 0 { out.push((hi << 4) as! u8); }
}

fn is_pdf_ws(ch: u8) -> bool {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == 12 || ch == 0;
}

fn is_pdf_delim(ch: u8) -> bool {
    return ch == '(' || ch == ')' || ch == '<' || ch == '>' || ch == '[' || ch == ']' || ch == '/' || ch == '%';
}

fn xform_pt(gs: const PdfGState&, x: f64, y: f64) -> f64, f64 {
    return gs.a * x + gs.c * y + gs.e, gs.b * x + gs.d * y + gs.f;
}

// Parse a decoded PDF content stream for page `page_index`:
// - Appends extracted visible text into `text_pool` (returning byte range start..end)
// - Appends structured vector & text draw commands into `cmds` + `cmd_text_pool`.
fn parse_content_stream(
    stream: const u8[:],
    page_index: i64,
    text_pool: u8[>..]&,
    cmds: PdfDrawCmd[>..]&,
    cmd_text_pool: u8[>..]&,
    xobjects: const PdfXObjectRef[:] = NO_XOBJECTS[..],
    fonts: const FontCMap[:] = NO_FONTS[..],
    cmap_entries: const CMapEntry[:] = NO_CMAP_ENTRIES[..],
    cmap_utf8: const u8[:] = ""
) -> i64, i64 {
    let text_start = text_pool.len;
    var gstack: PdfGState[..16] = [];
    var gs = PdfGState { .. };
    var nums: f64[..16] = [];
    var str_buf: u8[>..] = [];
    var has_str = false;
    var actual_key = false;
    var actual: u8[>..] = [];
    var marked_depth = 0;
    var replacement_depth = 0;
    var emitted = false;

    // BT resets the text and line matrices to identity. Td applies a
    // relative translation from that origin, independent of page margins.
    var tx: f64 = 0.0;
    var ty: f64 = 0.0;
    var font_pt: f64 = 12.0;
    var cur_font_idx: i64 = -1;
    var cur_bold: bool = false;
    var decoded_buf: u8[>..] = [];

    // Active vector path state (supports rects + polylines + cubic Bézier curves)
    var has_rect = false;
    var rx: f64 = 0.0; var ry: f64 = 0.0; var rw: f64 = 0.0; var rh: f64 = 0.0;
    var path_x: f64 = 0.0; var path_y: f64 = 0.0;
    var sub_x: f64 = 0.0; var sub_y: f64 = 0.0;
    var line_x0: f64[..256] = []; var line_y0: f64[..256] = [];
    var line_x1: f64[..256] = []; var line_y1: f64[..256] = [];
    var last_name: u8[..32] = "";

    var i = 0;
    while i < stream.len {
        while i < stream.len && is_pdf_ws(stream[i]) { i++; }
        if i >= stream.len { break; }
        let ch = stream[i];

        // Comment %...
        if ch == '%' {
            while i < stream.len && stream[i] != '\n' && stream[i] != '\r' { i++; }
            continue;
        }
        // Literal string (...)
        if ch == '(' {
            i++;
            str_buf.clear();
            var depth = 1;
            while i < stream.len && depth > 0 {
                let c = stream[i];
                if c == '\\' && i + 1 < stream.len {
                    i++;
                    let esc = stream[i];
                    if esc == 'n' { str_buf.push('\n'); }
                    else if esc == 'r' { str_buf.push('\r'); }
                    else if esc == 't' { str_buf.push('\t'); }
                    else { str_buf.push(esc); }
                } else if c == '(' {
                    depth++;
                    str_buf.push(c);
                } else if c == ')' {
                    depth--;
                    if depth > 0 { str_buf.push(c); }
                } else {
                    str_buf.push(c);
                }
                i++;
            }
            has_str = true;
            continue;
        }
        // Hex string <...> (not dictionary <<...>>)
        if ch == '<' {
            if i + 1 < stream.len && stream[i + 1] == '<' {
                i += 2;
                continue;
            }
            i++;
            let s0 = i;
            while i < stream.len && stream[i] != '>' { i++; }
            str_buf.clear();
            decode_pdf_hex_string(stream[s0..i], str_buf);
            if i < stream.len && stream[i] == '>' { i++; }
            has_str = true;
            continue;
        }
        // Array [...] (used by TJ operator: [(Hello) -20 (World)] TJ)
        if ch == '[' {
            i++;
            str_buf.clear();
            while i < stream.len && stream[i] != ']' {
                if stream[i] == '(' {
                    i++;
                    var depth = 1;
                    while i < stream.len && depth > 0 {
                        let c = stream[i];
                        if c == '\\' && i + 1 < stream.len { i++; str_buf.push(stream[i]); }
                        else if c == '(' { depth++; str_buf.push(c); }
                        else if c == ')' { depth--; if depth > 0 { str_buf.push(c); } }
                        else { str_buf.push(c); }
                        i++;
                    }
                } else if stream[i] == '<' {
                    i++;
                    let s0 = i;
                    while i < stream.len && stream[i] != '>' { i++; }
                    decode_pdf_hex_string(stream[s0..i], str_buf);
                    if i < stream.len && stream[i] == '>' { i++; }
                } else {
                    i++;
                }
            }
            if i < stream.len && stream[i] == ']' { i++; }
            has_str = str_buf.len > 0;
            continue;
        }
        // Name /F1
        if ch == '/' {
            let name = i;
            i++;
            while i < stream.len && !is_pdf_ws(stream[i]) && !is_pdf_delim(stream[i]) { i++; }
            actual_key = stream[name..i] == "/ActualText";
            last_name.clear();
            if i > name + 1 { last_name.append(stream[name + 1..min(i, name + 33)]); }
            continue;
        }
        if ch == '>' || ch == ']' || ch == ')' { i++; continue; }

        // Number or operator token
        let t0 = i;
        while i < stream.len && !is_pdf_ws(stream[i]) && !is_pdf_delim(stream[i]) { i++; }
        let tok = stream[t0..i];
        let num, okn = pdf_parse_num(tok);
        if okn {
            if nums.len < 16 { nums.push(num); }
            continue;
        }

        // Dispatch PDF operators
        if tok == "BDC" || tok == "BMC" {
            marked_depth++;
            if replacement_depth == 0 && tok == "BDC" && actual_key && has_str {
                actual.clear();
                if utf16be_text(str_buf[..],actual) {
                    replacement_depth = marked_depth;
                    emitted = false;
                }
            }
            actual_key = false;
            has_str = false;
        } else if tok == "EMC" {
            if marked_depth == replacement_depth { replacement_depth = 0; }
            marked_depth = max(0,marked_depth-1);
        } else if tok == "q" {
            if gstack.len < 16 { gstack.push(gs); }
        } else if tok == "Q" {
            if gstack.len > 0 {
                gs = gstack[gstack.len - 1];
                gstack.pop();
            }
        } else if tok == "cm" && nums.len >= 6 {
            let a = nums[nums.len - 6]; let b = nums[nums.len - 5];
            let c = nums[nums.len - 4]; let d = nums[nums.len - 3];
            let e = nums[nums.len - 2]; let f = nums[nums.len - 1];
            let det_scaled = trunc(clamp((a * d - b * c) * 1000.0,-1000000001.0,1000000001.0)) as i64;
            if policy::pdf_matrix_det_ok(det_scaled) {
                let na = a * gs.a + b * gs.c;
                let nb = a * gs.b + b * gs.d;
                let nc = c * gs.a + d * gs.c;
                let nd = c * gs.b + d * gs.d;
                let ne = e * gs.a + f * gs.c + gs.e;
                let nf = e * gs.b + f * gs.d + gs.f;
                gs.a = na; gs.b = nb; gs.c = nc; gs.d = nd; gs.e = ne; gs.f = nf;
            }
        } else if tok == "rg" && nums.len >= 3 {
            gs.fill_rgb = pdf_rgb_from_floats(nums[nums.len - 3], nums[nums.len - 2], nums[nums.len - 1]);
        } else if tok == "RG" && nums.len >= 3 {
            gs.stroke_rgb = pdf_rgb_from_floats(nums[nums.len - 3], nums[nums.len - 2], nums[nums.len - 1]);
        } else if tok == "g" && nums.len >= 1 {
            let v = nums[nums.len - 1];
            gs.fill_rgb = pdf_rgb_from_floats(v, v, v);
        } else if tok == "G" && nums.len >= 1 {
            let v = nums[nums.len - 1];
            gs.stroke_rgb = pdf_rgb_from_floats(v, v, v);
        } else if tok == "w" && nums.len >= 1 {
            gs.line_width = max(0.5, nums[nums.len - 1]);
        } else if tok == "re" && nums.len >= 4 {
            rx = nums[nums.len - 4]; ry = nums[nums.len - 3];
            rw = nums[nums.len - 2]; rh = nums[nums.len - 1];
            has_rect = true;
        } else if tok == "m" && nums.len >= 2 {
            path_x = nums[nums.len - 2]; path_y = nums[nums.len - 1];
            sub_x = path_x; sub_y = path_y;
        } else if tok == "l" && nums.len >= 2 {
            let nx = nums[nums.len - 2]; let ny = nums[nums.len - 1];
            if line_x0.len < 256 {
                line_x0.push(path_x); line_y0.push(path_y);
                line_x1.push(nx); line_y1.push(ny);
            }
            path_x = nx; path_y = ny;
        } else if (tok == "c" && nums.len >= 6) || ((tok == "v" || tok == "y") && nums.len >= 4) {
            let p0x = path_x; let p0y = path_y;
            var p1x = p0x; var p1y = p0y;
            var p2x = p0x; var p2y = p0y;
            var p3x = p0x; var p3y = p0y;
            if tok == "c" {
                p1x = nums[nums.len - 6]; p1y = nums[nums.len - 5];
                p2x = nums[nums.len - 4]; p2y = nums[nums.len - 3];
                p3x = nums[nums.len - 2]; p3y = nums[nums.len - 1];
            } else if tok == "v" {
                p2x = nums[nums.len - 4]; p2y = nums[nums.len - 3];
                p3x = nums[nums.len - 2]; p3y = nums[nums.len - 1];
            } else {
                p1x = nums[nums.len - 4]; p1y = nums[nums.len - 3];
                p3x = nums[nums.len - 2]; p3y = nums[nums.len - 1];
                p2x = p3x; p2y = p3y;
            }
            var prev_x = p0x; var prev_y = p0y;
            for step in 1..9 {
                let t = (step as f64) / 8.0;
                let u = 1.0 - t;
                let bx = u*u*u*p0x + 3.0*u*u*t*p1x + 3.0*u*t*t*p2x + t*t*t*p3x;
                let by = u*u*u*p0y + 3.0*u*u*t*p1y + 3.0*u*t*t*p2y + t*t*t*p3y;
                if line_x0.len < 256 {
                    line_x0.push(prev_x); line_y0.push(prev_y);
                    line_x1.push(bx); line_y1.push(by);
                }
                prev_x = bx; prev_y = by;
            }
            path_x = p3x; path_y = p3y;
        } else if tok == "h" {
            if line_x0.len < 256 && (path_x != sub_x || path_y != sub_y) {
                line_x0.push(path_x); line_y0.push(path_y);
                line_x1.push(sub_x); line_y1.push(sub_y);
            }
            path_x = sub_x; path_y = sub_y;
        } else if tok == "f" || tok == "f*" || tok == "F" || tok == "B" || tok == "B*" {
            if has_rect && cmds.len < 1024 {
                let x0, y0 = xform_pt(gs, rx, ry);
                let x1, y1 = xform_pt(gs, rx + rw, ry + rh);
                cmds.push(PdfDrawCmd {
                    page_index: page_index, kind: DRAW_FILL_RECT,
                    x: min(x0, x1), y: min(y0, y1), w: abs(x1 - x0), h: abs(y1 - y0),
                    color_rgb: gs.fill_rgb, ..
                });
            }
            if (tok == "B" || tok == "B*") && has_rect && cmds.len < 1024 {
                let x0, y0 = xform_pt(gs, rx, ry);
                let x1, y1 = xform_pt(gs, rx + rw, ry + rh);
                cmds.push(PdfDrawCmd {
                    page_index: page_index, kind: DRAW_STROKE_RECT,
                    x: min(x0, x1), y: min(y0, y1), w: abs(x1 - x0), h: abs(y1 - y0),
                    stroke_pt: gs.line_width, color_rgb: gs.stroke_rgb, ..
                });
            }
            if tok == "B" || tok == "B*" {
                for li in line_x0.len {
                    if cmds.len >= 1024 { break; }
                    let ax, ay = xform_pt(gs, line_x0[li], line_y0[li]);
                    let bx, by = xform_pt(gs, line_x1[li], line_y1[li]);
                    cmds.push(PdfDrawCmd {
                        page_index: page_index, kind: DRAW_LINE,
                        x: ax, y: ay, w: bx, h: by,
                        stroke_pt: gs.line_width, color_rgb: gs.stroke_rgb, ..
                    });
                }
            }
            has_rect = false;
            line_x0.clear(); line_y0.clear(); line_x1.clear(); line_y1.clear();
        } else if tok == "S" || tok == "s" {
            if has_rect && cmds.len < 1024 {
                let x0, y0 = xform_pt(gs, rx, ry);
                let x1, y1 = xform_pt(gs, rx + rw, ry + rh);
                cmds.push(PdfDrawCmd {
                    page_index: page_index, kind: DRAW_STROKE_RECT,
                    x: min(x0, x1), y: min(y0, y1), w: abs(x1 - x0), h: abs(y1 - y0),
                    stroke_pt: gs.line_width, color_rgb: gs.stroke_rgb, ..
                });
            }
            for li in line_x0.len {
                if cmds.len >= 1024 { break; }
                let ax, ay = xform_pt(gs, line_x0[li], line_y0[li]);
                let bx, by = xform_pt(gs, line_x1[li], line_y1[li]);
                cmds.push(PdfDrawCmd {
                    page_index: page_index, kind: DRAW_LINE,
                    x: ax, y: ay, w: bx, h: by,
                    stroke_pt: gs.line_width, color_rgb: gs.stroke_rgb, ..
                });
            }
            has_rect = false;
            line_x0.clear(); line_y0.clear(); line_x1.clear(); line_y1.clear();
        } else if tok == "W" || tok == "W*" {
            if has_rect {
                let x0, y0 = xform_pt(gs, rx, ry);
                let x1, y1 = xform_pt(gs, rx + rw, ry + rh);
                let nx0 = min(x0, x1); let ny0 = min(y0, y1);
                let nx1 = max(x0, x1); let ny1 = max(y0, y1);
                if gs.clip_active {
                    gs.clip_x0 = max(gs.clip_x0, nx0); gs.clip_y0 = max(gs.clip_y0, ny0);
                    gs.clip_x1 = min(gs.clip_x1, nx1); gs.clip_y1 = min(gs.clip_y1, ny1);
                } else {
                    gs.clip_active = true;
                    gs.clip_x0 = nx0; gs.clip_y0 = ny0; gs.clip_x1 = nx1; gs.clip_y1 = ny1;
                }
            }
        } else if tok == "BI" {
            // Inline Image: scan BI ... ID <data> EI safely without corrupting operator parsing.
            let id_rel = find(stream[i..], "ID");
            if id_rel >= 0 {
                let data_start = i + id_rel + 2;
                let ei_rel = find(stream[data_start..], "EI");
                if ei_rel >= 0 {
                    i = data_start + ei_rel + 2;
                    if cmds.len < 1024 {
                        let x0, y0 = xform_pt(gs, 0.0, 0.0);
                        let x1, y1 = xform_pt(gs, 1.0, 1.0);
                        cmds.push(PdfDrawCmd {
                            page_index: page_index, kind: DRAW_FILL_RECT,
                            x: min(x0, x1), y: min(y0, y1), w: abs(x1 - x0), h: abs(y1 - y0),
                            color_rgb: 0xE2E8F0, ..
                        });
                    }
                } else {
                    i = stream.len;
                }
            }
        } else if tok == "n" {
            has_rect = false;
            line_x0.clear(); line_y0.clear(); line_x1.clear(); line_y1.clear();
        } else if tok == "Do" && xobjects.len > 0 && last_name.len > 0 {
            for xo in xobjects {
                if xo.name[..] == last_name[..] && xo.image_index >= 0 && cmds.len < 1024 {
                    let x0, y0 = xform_pt(gs, 0.0, 0.0);
                    let x1, y1 = xform_pt(gs, 1.0, 1.0);
                    cmds.push(PdfDrawCmd {
                        page_index: page_index, kind: DRAW_IMAGE,
                        x: min(x0, x1), y: min(y0, y1), w: abs(x1 - x0), h: abs(y1 - y0),
                        image_index: xo.image_index, ..
                    });
                    break;
                }
            }
            last_name.clear();
        } else if tok == "BT" {
            tx = 0.0; ty = 0.0;
        } else if tok == "Tf" && nums.len >= 1 {
            font_pt = max(6.0, min(72.0, abs(nums[nums.len - 1])));
            cur_font_idx = -1;
            cur_bold = false;
            for fm, fi in fonts {
                if fm.name[..] == last_name[..] {
                    cur_font_idx = fi;
                    cur_bold = fm.is_bold;
                    break;
                }
            }
        } else if (tok == "Td" || tok == "TD") && nums.len >= 2 {
            tx += nums[nums.len - 2];
            ty += nums[nums.len - 1];
        } else if tok == "Tm" && nums.len >= 6 {
            tx = nums[nums.len - 2];
            ty = nums[nums.len - 1];
        } else if tok == "T*" {
            ty -= font_pt * 1.25;
        } else if (tok == "Tj" || tok == "TJ" || tok == "'") && has_str {
            if tok == "'" { ty -= font_pt * 1.25; }
            // One logical span may require several physical font runs.
            if replacement_depth > 0 {
                str_buf.clear();
                if !emitted { str_buf.append(actual[..]); emitted = true; }
            } else if cur_font_idx >= 0 && cur_font_idx < fonts.len && fonts[cur_font_idx].has_cmap {
                if decode_with_cmap(fonts[cur_font_idx], cmap_entries, cmap_utf8, str_buf[..], decoded_buf) {
                    str_buf.clear();
                    str_buf.append(decoded_buf[..]);
                }
            }
            if str_buf.len > 0 {
                if text_pool.len > text_start { text_pool.push(' '); }
                text_pool.append(str_buf[..]);
                if cmds.len < 512 {
                    let gx, gy = xform_pt(gs, tx, ty);
                    let clipped_out = gs.clip_active && (gx + 4.0 < gs.clip_x0 || gx > gs.clip_x1 || gy + font_pt < gs.clip_y0 || gy - 4.0 > gs.clip_y1);
                    if !clipped_out {
                        let toff = cmd_text_pool.len;
                        cmd_text_pool.append(str_buf[..]);
                        cmds.push(PdfDrawCmd {
                            page_index: page_index, kind: DRAW_TEXT,
                            x: gx, y: gy, font_pt: font_pt,
                            color_rgb: gs.fill_rgb,
                            search_off: text_pool.len - str_buf.len, text_off: toff, text_len: str_buf.len,
                            bold: cur_bold, ..
                        });
                    }
                }
            }
            has_str = false;
        }
        nums.clear();
    }
    return text_start, text_pool.len - text_start;
}
