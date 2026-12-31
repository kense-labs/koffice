// Pure-K Rich Text Format (.rtf) parser with bounded group nesting,
// ignorable destination skipping, hex escapes (\'hh), and Unicode escapes (\uN).
namespace rtf;
import std;

const MAX_RTF_BYTES: i64 = 8388608; // 8 MiB
const MAX_RTF_DEPTH: i64 = 256;

fn is_rtf(raw: const u8[:]) -> bool {
    return raw.len >= 6 && raw.len <= MAX_RTF_BYTES && starts_with(raw, "{\\rtf");
}

fn hex_nibble(c: u8) -> i64 {
    if c >= '0' && c <= '9' { return (c - '0') as i64; }
    if c >= 'a' && c <= 'f' { return (c - 'a') as i64 + 10; }
    if c >= 'A' && c <= 'F' { return (c - 'A') as i64 + 10; }
    return -1;
}

fn append_utf8(out: u8[>..]&, cp: i64) {
    if cp <= 0 || cp > 0x10FFFF { return; }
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

fn is_skip_dest(word: const u8[:]) -> bool {
    return word == "fonttbl" || word == "colortbl" || word == "stylesheet" ||
           word == "info" || word == "pict" || word == "object" || word == "fldinst";
}

// Parse RTF bytes into UTF-8 paragraphs separated by '\n'.
// Rejects malformed/unbalanced braces and excessive nesting fail-closed.
fn extract_text(raw: const u8[:], out: u8[>..]&) -> bool {
    if !is_rtf(raw) { return false; }
    out.clear();
    var depth: i64 = 0;
    var skip_stack: bool[256] = [false; 256];
    var uc_stack: i64[256] = [1; 256];
    var skip_chars: i64 = 0;
    var i: i64 = 0;

    while i < raw.len {
        let ch = raw[i];
        if ch == '{' {
            if depth >= MAX_RTF_DEPTH { return false; }
            let parent_skip = if depth > 0 { skip_stack[depth - 1] } else { false };
            let parent_uc = if depth > 0 { uc_stack[depth - 1] } else { 1 };
            skip_stack[depth] = parent_skip;
            uc_stack[depth] = parent_uc;
            depth++;
            i++;
            continue;
        }
        if ch == '}' {
            if depth <= 0 { return false; }
            depth--;
            i++;
            continue;
        }
        if depth <= 0 {
            if ch == ' ' || ch == '\r' || ch == '\n' || ch == '\t' { i++; continue; }
            return false;
        }
        let skipping = skip_stack[depth - 1];
        if ch == '\r' || ch == '\n' { i++; continue; }
        if ch == '\\' {
            i++;
            if i >= raw.len { return false; }
            let nxt = raw[i];
            if nxt == '\\' || nxt == '{' || nxt == '}' {
                if !skipping {
                    if skip_chars > 0 { skip_chars--; } else { out.push(nxt); }
                }
                i++;
                continue;
            }
            if nxt == '*' {
                skip_stack[depth - 1] = true;
                i++;
                continue;
            }
            if nxt == '\'' {
                if i + 2 >= raw.len { return false; }
                let hi = hex_nibble(raw[i + 1]);
                let lo = hex_nibble(raw[i + 2]);
                if hi < 0 || lo < 0 { return false; }
                let byte_val = (hi << 4) | lo;
                if !skipping {
                    if skip_chars > 0 { skip_chars--; }
                    else if byte_val < 128 { out.push(byte_val as! u8); }
                    else { append_utf8(out, byte_val); }
                }
                i += 3;
                continue;
            }
            if nxt == '~' {
                if !skipping && skip_chars == 0 { out.push(' '); }
                i++;
                continue;
            }
            // Control word: ASCII letters followed by optional signed integer
            let wstart = i;
            while i < raw.len && ((raw[i] >= 'a' && raw[i] <= 'z') || (raw[i] >= 'A' && raw[i] <= 'Z')) {
                i++;
            }
            let word = raw[wstart..i];
            var has_num = false;
            var neg = false;
            var num: i64 = 0;
            if i < raw.len && raw[i] == '-' { neg = true; i++; }
            while i < raw.len && raw[i] >= '0' && raw[i] <= '9' {
                has_num = true;
                if num < 1000000 { num = num * 10 + (raw[i] - '0') as i64; }
                i++;
            }
            if neg { num = -num; }
            if i < raw.len && raw[i] == ' ' { i++; }

            if is_skip_dest(word) {
                skip_stack[depth - 1] = true;
            } else if word == "uc" && has_num && num >= 0 && num <= 16 {
                uc_stack[depth - 1] = num;
            } else if !skipping {
                if word == "par" || word == "line" {
                    out.push('\n');
                } else if word == "tab" {
                    out.push('\t');
                } else if word == "u" && has_num {
                    let cp = if num < 0 { num + 65536 } else { num };
                    append_utf8(out, cp);
                    skip_chars = uc_stack[depth - 1];
                }
            }
            continue;
        }
        if !skipping {
            if skip_chars > 0 { skip_chars--; } else { out.push(ch); }
        }
        i++;
    }
    return depth == 0;
}
