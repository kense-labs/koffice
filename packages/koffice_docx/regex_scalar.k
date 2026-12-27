// Translate a character class to whole UTF-8 scalars for the byte matcher.
// Keep ASCII literals, ranges and case folding in the native regex compiler.
namespace regex_scalar;
import std;
import .regex_ranges;
import text.unicode;
import .regex_classes;
import .named_identity;

const MULTIBYTE: const u8[:] = "[\\xc2-\\xdf][\\x80-\\xbf]|[\\xe0-\\xef][\\x80-\\xbf]{2}|[\\xf0-\\xf4][\\x80-\\xbf]{3}";

fn dot(newline: bool, out: u8[>..]&) {
    let single = if newline { "[\\x00-\\x7f]" } else { "[\\x00-\\x09\\x0b-\\x7f]" };
    format(out,"(?:",single,"|",MULTIBYTE,")");
}

fn shorthand(c: u8) -> bool {
    return c == 'w' || c == 's' || c == 'd' || c == 'W' || c == 'S' || c == 'D';
}

fn alternatives(body: const u8[:], kind: u8, inverse: bool, out: u8[>..]&) {
    if kind == 0 && !inverse { format(out,"[",body,"]"); return; }
    out.append("(?:[");
    if inverse { out.append("^\\x80-\\xff"); }
    if kind >= 'A' && kind <= 'Z' {
        out.push('\\');
        out.push(kind+32);
    } else { out.append(body); }
    out.append("]|");
    let code = if kind >= 'A' && kind <= 'Z' { kind+32 } else { kind };
    if code == 'w' { out.append(if inverse { regex_classes::NOT_WORD } else { regex_classes::WORD }); }
    else if code == 'd' { out.append(if inverse { regex_classes::NOT_DECIMAL } else { regex_classes::DECIMAL }); }
    else if code == 's' { out.append(if inverse { regex_classes::NOT_SPACE } else { regex_classes::SPACE }); }
    else { out.append(MULTIBYTE); }
    out.push(')');
}

// The only ASCII classes with non-ASCII peers in the pinned folding data.
fn ascii_bridge(c: u8) -> bool {
    return c == 'K' || c == 'k' || c == 'S' || c == 's';
}

fn literal(cp: i64, fold: bool, out: u8[>..]&) -> bool {
    var value = cp;
    out.append("(?:");
    while true {
        if !unicode::encode_rune(value as! u32,out) { return false; }
        if !fold { break; }
        value += ooxml::named_lookup(regex_classes::FOLD[..],value);
        if value == cp { break; }
        out.push('|');
    }
    out.push(')');
    return true;
}

fn escape(pattern: const u8[:], i: i64&, out: u8[>..]&, fold: bool = false) -> bool {
    if i+1 >= pattern.len || pattern[i+1] >= 128 { return false; }
    let c = pattern[i+1];
    if shorthand(c) {
        alternatives(pattern[i..i+2],c,c < 'a',out);
    } else if c == 'x' || c == 'u' || c == 'U' {
        i += 2;
        let scalar = hex_scalar(pattern,i,c);
        if scalar < 0 { return false; }
        if scalar >= 128 || fold && ascii_bridge(scalar as! u8) { return literal(scalar,fold,out); }
        byte_escape(scalar,out);
        return true;
    } else if c == 'b' || c == 'B' || c == 'p' || c == 'P' {
        return false;
    } else { out.append(pattern[i..i+2]); }
    i += 2;
    return true;
}

fn bracket(pattern: const u8[:], i: i64&, out: u8[>..]&, fold: bool = false) -> bool {
    i++;
    var inverse = i < pattern.len && pattern[i] == '^';
    if inverse { i++; }
    if !inverse && i+4 < pattern.len && pattern[i] == '\\' && pattern[i+2] == '\\' && pattern[i+4] == ']' &&
       shorthand(pattern[i+1]) && (pattern[i+1] ^ pattern[i+3]) == 32 {
        dot(true,out);
        i += 5;
        return true;
    }
    let first = i;
    var kind: u8 = 0;
    var scalar_class = false;
    while i < pattern.len {
        let c = pattern[i];
        if c == '[' { return false; }
        if c >= 128 { scalar_class = true; }
        if c == ']' && i > first { break; }
        if c == '\\' {
            i++;
            if i >= pattern.len || pattern[i] >= 128 { return false; }
            let code = pattern[i];
            if code == 'x' || code == 'u' || code == 'U' { scalar_class = true; }
            if shorthand(code) {
                if kind != 0 && kind != code { scalar_class = true; }
                kind = code;
            }
        }
        i++;
    }
    if i == pattern.len { return false; }
    let body = pattern[first..i];
    i++;
    if scalar_class || fold && (kind == 0 || body.len > 2 && kind != 'w') {
        return render_ranges(body,inverse,fold,out);
    }
    if kind >= 'A' && kind <= 'Z' {
        if body.len != 2 { return render_ranges(body,inverse,fold,out); }
        inverse = !inverse;
    }
    // Prepending the high-byte exclusion would change a literal leading '-' or ']'.
    if inverse && (body[0] == '-' || body[0] == ']') { return false; }
    alternatives(body,kind,inverse,out);
    return true;
}
