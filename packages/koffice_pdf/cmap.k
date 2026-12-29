// Pure-K PDF Type0 / CIDFont /ToUnicode CMap Parser & UTF-16BE -> UTF-8 Decoder.
// Layer 1 Pure (zero host I/O, zero external C dependencies).
namespace pdf;
import std;

struct CMapEntry {
    code: i64 = 0,
    code_bytes: i64 = 1,
    utf8_off: i64 = 0,
    utf8_len: i64 = 0,
}

struct FontCMap {
    name: u8[..32] = "",
    is_bold: bool = false,
    has_cmap: bool = false,
    start: i64 = 0,
    count: i64 = 0,
}

const NO_FONTS: FontCMap[0] = [];
const NO_CMAP_ENTRIES: CMapEntry[0] = [];

// Provably bounded CMap bfrange guard (anti-DoS & overflow safety).
fn cmap_range_ok(lo: i64, hi: i64, count: i64) -> bool
    ensures valid: result == (lo >= 0 && hi >= lo && (hi - lo) <= 256 && count >= 0 && count <= 4096)
{
    return lo >= 0 && hi >= lo && (hi - lo) <= 256 && count >= 0 && count <= 4096;
}

fn cmap_hex_nib(ch: u8) -> i64 {
    if ch >= '0' && ch <= '9' { return ch - '0'; }
    if ch >= 'a' && ch <= 'f' { return 10 + (ch - 'a'); }
    if ch >= 'A' && ch <= 'F' { return 10 + (ch - 'A'); }
    return -1;
}

fn cmap_append_utf8(cp: i64, out: u8[>..]&) {
    if cp < 0 || cp > 0x10FFFF { return; }
    if cp < 0x80 {
        out.push(cp as! u8);
    } else if cp < 0x800 {
        out.push((0xC0 | (cp >> 6)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else if cp < 0x10000 {
        out.push((0xE0 | (cp >> 12)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else {
        out.push((0xF0 | (cp >> 18)) as! u8);
        out.push((0x80 | ((cp >> 12) & 0x3F)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    }
}

fn cmap_parse_hex_token(s: const u8[:], pos: i64&, hex_out: u8[>..]&) -> bool {
    hex_out.clear();
    while pos < s.len && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n') { pos++; }
    if pos >= s.len || s[pos] != '<' { return false; }
    pos++;
    var hi = -1;
    while pos < s.len && s[pos] != '>' {
        let n = cmap_hex_nib(s[pos]);
        if n >= 0 {
            if hi < 0 { hi = n; }
            else { hex_out.push(((hi << 4) | n) as! u8); hi = -1; }
        }
        pos++;
    }
    if hi >= 0 { hex_out.push((hi << 4) as! u8); }
    if pos < s.len && s[pos] == '>' { pos++; }
    return hex_out.len > 0;
}

fn cmap_bytes_to_int(b: const u8[:]) -> i64 {
    var v: i64 = 0;
    for ch in b[..min(b.len, 4)] { v = (v << 8) | ch; }
    return v;
}

fn cmap_utf16be_to_utf8(b: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i + 1 < b.len {
        let u1: i64 = ((b[i] as i64) << 8) | b[i + 1];
        i += 2;
        if u1 >= 0xD800 && u1 <= 0xDBFF && i + 1 < b.len {
            let u2: i64 = ((b[i] as i64) << 8) | b[i + 1];
            if u2 >= 0xDC00 && u2 <= 0xDFFF {
                i += 2;
                cmap_append_utf8(0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00), out);
                continue;
            }
        }
        cmap_append_utf8(u1, out);
    }
}

fn parse_tounicode_cmap(stream: const u8[:], font_name: const u8[:], is_bold: bool,
                        fonts: FontCMap[>..]&, entries: CMapEntry[>..]&, utf8_pool: u8[>..]&) {
    var fm = FontCMap { is_bold: is_bold, has_cmap: false, start: entries.len, count: 0, .. };
    fm.name.append(font_name[..min(font_name.len, 32)]);
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var c: u8[>..] = [];
    var pos = 0;
    while pos < stream.len && entries.len < 4096 {
        let bfchar = find(stream[pos..], "beginbfchar");
        let bfrange = find(stream[pos..], "beginbfrange");
        if bfchar < 0 && bfrange < 0 { break; }
        let is_char = bfchar >= 0 && (bfrange < 0 || bfchar < bfrange);
        if is_char {
            pos += bfchar + 11;
            let end_rel = find(stream[pos..], "endbfchar");
            let lim = if end_rel >= 0 { pos + end_rel } else { stream.len };
            while pos < lim && entries.len < 4096 {
                if !cmap_parse_hex_token(stream[..lim], pos, a) { break; }
                if !cmap_parse_hex_token(stream[..lim], pos, b) { break; }
                let u0 = utf8_pool.len;
                cmap_utf16be_to_utf8(b[..], utf8_pool);
                if utf8_pool.len > u0 {
                    entries.push(CMapEntry { code: cmap_bytes_to_int(a[..]), code_bytes: max(1, min(2, a.len)), utf8_off: u0, utf8_len: utf8_pool.len - u0 });
                }
            }
            pos = if end_rel >= 0 { lim + 9 } else { stream.len };
        } else {
            pos += bfrange + 12;
            let end_rel = find(stream[pos..], "endbfrange");
            let lim = if end_rel >= 0 { pos + end_rel } else { stream.len };
            while pos < lim && entries.len < 4096 {
                if !cmap_parse_hex_token(stream[..lim], pos, a) { break; }
                if !cmap_parse_hex_token(stream[..lim], pos, b) { break; }
                let lo = cmap_bytes_to_int(a[..]);
                let hi = cmap_bytes_to_int(b[..]);
                let cb = max(1, min(2, a.len));
                while pos < lim && (stream[pos] == ' ' || stream[pos] == '\t' || stream[pos] == '\r' || stream[pos] == '\n') { pos++; }
                if pos < lim && stream[pos] == '[' {
                    pos++;
                    var cur = lo;
                    while pos < lim && stream[pos] != ']' && cur <= hi && entries.len < 4096 {
                        if !cmap_parse_hex_token(stream[..lim], pos, c) { break; }
                        let u0 = utf8_pool.len;
                        cmap_utf16be_to_utf8(c[..], utf8_pool);
                        if utf8_pool.len > u0 {
                            entries.push(CMapEntry { code: cur, code_bytes: cb, utf8_off: u0, utf8_len: utf8_pool.len - u0 });
                        }
                        cur++;
                        while pos < lim && (stream[pos] == ' ' || stream[pos] == '\t' || stream[pos] == '\r' || stream[pos] == '\n') { pos++; }
                    }
                    if pos < lim && stream[pos] == ']' { pos++; }
                } else {
                    if !cmap_parse_hex_token(stream[..lim], pos, c) { break; }
                    if cmap_range_ok(lo, hi, entries.len) {
                        var base_cp = cmap_bytes_to_int(c[..]);
                        for code in lo..hi + 1 {
                            if entries.len >= 4096 { break; }
                            let u0 = utf8_pool.len;
                            cmap_append_utf8(base_cp + (code - lo), utf8_pool);
                            if utf8_pool.len > u0 {
                                entries.push(CMapEntry { code: code, code_bytes: cb, utf8_off: u0, utf8_len: utf8_pool.len - u0 });
                            }
                        }
                    }
                }
            }
            pos = if end_rel >= 0 { lim + 10 } else { stream.len };
        }
    }
    fm.count = entries.len - fm.start;
    fm.has_cmap = fm.count > 0;
    fonts.push(fm);
}

fn decode_with_cmap(font: FontCMap, entries: const CMapEntry[:], utf8_pool: const u8[:],
                    raw: const u8[:], out: u8[>..]&) -> bool {
    if !font.has_cmap || font.count <= 0 || raw.len == 0 { return false; }
    out.clear();
    var matched = 0;
    var i = 0;
    while i < raw.len {
        var found = false;
        // Prefer 2-byte CID match first when available
        if i + 1 < raw.len {
            let c2: i64 = ((raw[i] as i64) << 8) | raw[i + 1];
            for k in font.start..font.start + font.count {
                if k >= entries.len { break; }
                let e = entries[k];
                if e.code_bytes == 2 && e.code == c2 {
                    out.append(utf8_pool[e.utf8_off..e.utf8_off + e.utf8_len]);
                    i += 2;
                    matched++;
                    found = true;
                    break;
                }
            }
        }
        if !found {
            let c1: i64 = raw[i];
            for k in font.start..font.start + font.count {
                if k >= entries.len { break; }
                let e = entries[k];
                if e.code_bytes == 1 && e.code == c1 {
                    out.append(utf8_pool[e.utf8_off..e.utf8_off + e.utf8_len]);
                    i++;
                    matched++;
                    found = true;
                    break;
                }
            }
        }
        if !found {
            let ch = raw[i];
            if ch >= 32 && ch < 127 { out.push(ch); }
            i++;
        }
    }
    return matched > 0 && out.len > 0;
}
