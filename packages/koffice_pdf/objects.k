// Bounded lexical reader for PDF object dictionaries, arrays and classic xrefs.
// All ranges point into the original byte buffer. Never search a stream's
// binary payload for object names, /Page markers or "endstream".
namespace pdf;
import std;
import .vector_render;

const PDF_MAX_OBJECTS: i64 = 262144;
const PDF_MAX_PAGES: i64 = 16384;

fn skip_ws(b: const u8[:], start: i64) -> i64 {
    var i = start;
    while i >= 0 && i < b.len {
        if is_pdf_ws(b[i]) { i++; }
        else if b[i] == '%' {
            while i < b.len && b[i] != '\r' && b[i] != '\n' { i++; }
        } else { break; }
    }
    return i;
}

fn word_end(b: const u8[:], start: i64) -> i64 {
    var i = start;
    while i < b.len && !is_pdf_ws(b[i]) && !is_pdf_delim(b[i]) { i++; }
    return i;
}

fn integer(b: const u8[:], start: i64) -> i64, i64 {
    let p = skip_ws(b, start);
    if p < 0 || p >= b.len { return -1, -1; }
    let e = word_end(b, p);
    if e == p || e - p > 10 { return -1, -1; }
    var n: i64 = 0;
    for ch in b[p..e] {
        if ch < '0' || ch > '9' { return -1, -1; }
        n = n * 10 + ch - 48;
    }
    return n, e;
}

// Only generation zero references are writable in the current classic reader.
fn reference(b: const u8[:], start: i64) -> i64, i64 {
    let id, e = integer(b, start);
    if id <= 0 { return -1, -1; }
    let gen, z = integer(b, e);
    let r = skip_ws(b, z);
    if gen != 0 || r < 0 || r >= b.len || b[r] != 'R' || word_end(b,r) != r+1 { return -1, -1; }
    return id, r+1;
}

recursive fn value_end(b: const u8[:], p: i64, depth: i64) -> i64 {
    if p < 0 || p >= b.len || depth > 32 { return -1; }
    let ch = b[p];
    var i = p+1;
    if ch == '(' {
        var parens = 1;
        while i < b.len {
            let c = b[i]; i++;
            if c == '\\' { i++; }
            else if c == '(' { parens++; }
            else if c == ')' { parens--; if parens == 0 { return i; } }
        }
        return -1;
    }
    if ch == '<' && i < b.len && b[i] != '<' {
        while i < b.len && b[i] != '>' {
            if !is_pdf_ws(b[i]) && hex_nibble(b[i]) < 0 { return -1; }
            i++;
        }
        return if i < b.len { i+1 } else { -1 };
    }
    if ch == '/' { return word_end(b, i); }
    if ch == '[' || ch == '<' {
        let dict = ch == '<';
        if dict { i++; }
        while i < b.len {
            i = skip_ws(b, i);
            if i >= b.len { break; }
            if !dict && b[i] == ']' { return i+1; }
            if dict {
                if i+1 < b.len && b[i..i+2] == ">>" { return i+2; }
                if b[i] != '/' { return -1; }
                i = skip_ws(b, word_end(b, i+1));
            }
            let next = value_end(b, i, depth+1);
            if next <= i { return -1; }
            i = next;
        }
        return -1;
    }
    if ch >= '0' && ch <= '9' {
        let obj, end = reference(b, p);
        if obj > 0 { return end; }
    }
    let e = word_end(b, p);
    return if e > p { e } else { -1 };
}

// Return the extent of a top-level key's value. A duplicate key is ambiguous
// and may not be silently overwritten.
fn dict_range(dict: const u8[:], key: const u8[:]) -> i64, i64 {
    if !starts_with(dict, "<<") { return -1, -1; }
    var i = skip_ws(dict, 2);
    var a = 0;
    var z = 0;
    while i < dict.len && dict[i] == '/' {
        let k = word_end(dict, i+1);
        let v = skip_ws(dict, k);
        let e = value_end(dict, v, 0);
        if e <= v || find(dict[i..k], "#") >= 0 { return -1, -1; }
        if dict[i..k] == key {
            if a > 0 { return -1, -1; }
            a = v; z = e;
        }
        i = skip_ws(dict, e);
    }
    if i+2 != dict.len || dict[i..] != ">>" { return -1, -1; }
    return a, z;
}

fn field(dict: const u8[:], key: const u8[:]) -> const u8[:] {
    let a, z = dict_range(dict, key);
    if a <= 0 { return ""; }
    return dict[a..z];
}

fn ref_id(b: const u8[:]) -> i64 {
    let id, e = reference(b, 0);
    return if e == b.len { id } else { -1 };
}

fn get_dict(raw: const u8[:], offsets: const i64[:], id: i64) -> const u8[:], i64 {
    if id <= 0 || id >= offsets.len { return "", -1; }
    let a = offsets[id];
    if a < 0 || a+2 > raw.len || raw[a..a+2] != "<<" { return "", -1; }
    let e = value_end(raw, a, 0);
    if e <= a { return "", -1; }
    return raw[a..e], e;
}

fn read_xref(raw: const u8[:], body: i64[>..]&, offsets: i64[>..]&) -> i64, i64, i64 {
    let last = rfind(raw, "startxref");
    if last < 0 || !ends_with(trim(raw), "%%EOF") { return -1, -1, -1; }
    let pos, end = integer(raw, last+9);
    if pos < 0 || pos + 4 >= last || raw[pos..pos+4] != "xref" || trim(raw[end..]) != "%%EOF" {
        return -1, -1, -1;
    }
    let first, h = integer(raw, pos+4);
    let count, start = integer(raw, h);
    if first != 0 || count < 3 || count > PDF_MAX_OBJECTS { return -1, -1, -1; }
    var p = start;
    for i in count {
        let off, e = integer(raw, p);
        let gen, z = integer(raw, e);
        p = skip_ws(raw, z);
        if off < 0 || off >= pos || p < 0 || p >= last { return -1, -1, -1; }
        if i == 0 {
            if raw[p] != 'f' || off != 0 || gen != 65535 { return -1, -1, -1; }
            body.push(0);
        } else {
            if raw[p] != 'n' || gen != 0 { return -1, -1, -1; }
            let id, j = integer(raw, off);
            let version, k = integer(raw, j);
            let q = skip_ws(raw, k);
            if id != i || version != 0 || q < 0 || q+3 >= pos || raw[q..q+3] != "obj" || word_end(raw,q) != q+3 {
                return -1, -1, -1;
            }
            body.push(skip_ws(raw, q+3));
        }
        offsets.push(off);
        p++;
    }
    p = skip_ws(raw,p);
    if p+7 >= last || raw[p..p+7] != "trailer" { return -1, -1, -1; }
    let a = skip_ws(raw,p+7);
    let z = value_end(raw, a, 0);
    if z <= a || skip_ws(raw,z) != last { return -1, -1, -1; }
    let trailer = raw[a..z];
    let size, _ = integer(field(trailer,"/Size"),0);
    let enc, _ = dict_range(trailer,"/Encrypt");
    let hybrid, _ = dict_range(trailer,"/XRefStm");
    if size != count || enc != 0 || hybrid != 0 { return -1, -1, -1; }
    return pos, a, z;
}

// Consume each scalar exactly once. A malformed token must reject the box,
// including stray delimiters or CR/LF-separated malformed entries.
fn number_array(b: const u8[:], nums: f64[..4]&) -> bool {
    if b.len < 2 || b[0] != '[' || b[b.len-1] != ']' { return false; }
    var i = skip_ws(b,1);
    while i < b.len-1 {
        let e = word_end(b, i);
        if e <= i || e-i > 24 || nums.len >= 4 { return false; }
        let n, ok = pdf_parse_num(b[i..e]);
        if !ok || n < -1000000.0 || n > 1000000.0 { return false; }
        nums.push(n);
        i = skip_ws(b,e);
    }
    return i == b.len-1;
}

fn ref_list(b: const u8[:], refs: i64[>..]&) -> bool {
    refs.clear();
    if b.len == 0 { return true; }
    if b[0] != '[' || b[b.len-1] != ']' { return false; }
    var i = skip_ws(b,1);
    while i < b.len-1 {
        let id, end = reference(b,i);
        if id <= 0 || refs.len >= PDF_MAX_PAGES { return false; }
        refs.push(id);
        i = skip_ws(b,end);
    }
    return i == b.len-1;
}

// Annotation Contents written by this editor are UTF-16BE with a BOM.
// Keep supplementary codepoints paired across the conversion.
fn utf16be_text(src: const u8[:], out: u8[>..]&) -> bool {
    if src.len < 2 || src.len % 2 != 0 || src[0] != 254 || src[1] != 255 { return false; }
    var i = 2;
    while i < src.len {
        var cp = (src[i] as i64) * 256 + src[i+1];
        i += 2;
        if cp >= 0xD800 && cp <= 0xDBFF {
            if i+2 > src.len { return false; }
            let lo = (src[i] as i64) * 256 + src[i+1];
            if lo < 0xDC00 || lo > 0xDFFF { return false; }
            cp = (cp - 0xD800)*1024 + lo - 0xDC00 + 0x10000;
            i += 2;
        } else if cp >= 0xDC00 && cp <= 0xDFFF { return false; }
        push_utf8(out,cp);
    }
    return true;
}

fn hex_word(out: u8[>..]&, n: i64) {
    let alphabet = "0123456789ABCDEF";
    for i in 4 { out.push(alphabet[(n >> ((3-i)*4)) & 15]); }
}

fn annotation_contents(out: u8[>..]&, text: const u8[:]) {
    out.append("<FEFF");
    each_utf8(text) { cp =>
        if cp <= 0xFFFF { hex_word(out,cp); }
        else {
            hex_word(out,0xD800 + ((cp-0x10000) >> 10));
            hex_word(out,0xDC00 + ((cp-0x10000) & 1023));
        }
    }
    out.push('>');
}

fn annotation_text(s: const u8[:], text: u8[>..]&) -> bool {
    if s.len > 2048 || s.len < 2 { return false; }
    if s[0] == '<' {
        var bytes: u8[>..] = [];
        decode_pdf_hex_string(s[1..s.len-1],bytes);
        return utf16be_text(bytes[..],text);
    }
    if s[0] != '(' { return false; }
    var i = 1;
    while i < s.len-1 {
        var ch = s[i]; i++;
        if ch == '\\' {
            if i >= s.len-1 { return false; }
            ch = s[i]; i++;
            if ch == 'n' { ch = '\n'; }
            else if ch == 'r' { ch = '\r'; }
            else if ch != '(' && ch != ')' && ch != '\\' { return false; }
        }
        if ch > 127 { return false; }
        text.push(ch);
    }
    return true;
}

fn replace_value(dict: const u8[:], key: const u8[:], value: const u8[:], out: u8[>..]&) -> bool {
    let a, z = dict_range(dict,key);
    if a < 0 { return false; }
    out.clear();
    if a == 0 {
        out.append(dict[..dict.len-2]);
        out.push(' '); out.append(key); out.push(' '); out.append(value); out.append(" >>");
    } else {
        out.append(dict[..a]); out.append(value); out.append(dict[z..]);
    }
    return true;
}
