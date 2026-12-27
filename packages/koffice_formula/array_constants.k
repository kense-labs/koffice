// A constant is rectangular and contains only scalar tokens. Keeping byte
// intervals avoids allocating a full grid of Values during syntax checks.
namespace formula;
import std;
import .syntax;
import .types;

struct Literal {
    first: i64,
    end: i64,
}

root struct ConstantArray {
    rows: i64 = 0,
    cols: i64 = 0,
    depth: i64 = 2,
    items: Literal[>..] = [],
}

fn constant_token(src: const u8[:], s: Syntax&, values: ConstantArray&) -> bool {
    let start = s.pos;
    let ch = src[start];
    if ch == '"' { return quoted_token(src,s,ch); }
    if ch == '#' { return error_token(src,s); }
    if name_start(ch) {
        identifier(src,s);
        let name = lower_ascii(src[start..s.pos]);
        return name[..] == "true" || name[..] == "false";
    }
    if ch == '-' || ch == '+' { s.pos++; spaces(src,s); values.depth = 3; }
    if s.pos >= src.len || (!ascii::is_digit(src[s.pos]) && src[s.pos] != '.') { return false; }
    var number = Operand { .. };
    return numeric_atom(src,s,number);
}

fn constant_array(src: const u8[:], s: Syntax&, values: ConstantArray&) -> bool {
    s.pos++;
    var width = 0;
    var ragged = false;
    loop {
        spaces(src,s);
        if s.pos == src.len { return syntax_error(s,s.pos,"Array constant is not closed with `}`."); }
        let start = s.pos;
        if src[start] == '}' || src[start] == ';' || src[start] == ',' {
            return syntax_error(s,start,"Array constants cannot contain an empty row.");
        }
        if !constant_token(src,s,values) { return syntax_error(s,start,"Array constants may contain only scalar literals."); }
        values.items.push(Literal { first: start, end: s.pos });
        width++;
        spaces(src,s);
        if s.pos == src.len { return syntax_error(s,s.pos,"Array constant is not closed with `}`."); }
        let sep = src[s.pos];
        if sep != ',' && sep != ';' && sep != '}' { return syntax_error(s,start,"Array constants may contain only scalar literals."); }
        s.pos++;
        if sep == ',' { continue; }
        if values.rows == 0 { values.cols = width; }
        if width != values.cols { ragged = true; }
        values.rows++;
        width = 0;
        if sep == '}' {
            if ragged { return syntax_error(s,s.pos-1,"Array constant rows must have equal widths."); }
            return true;
        }
    }
}

fn constant_value(src: const u8[:], span: Literal) -> Value {
    let raw = src[span.first..span.end];
    if raw[0] == '"' {
        var text: u8[>..] = [];
        var i = 1;
        while i < raw.len-1 {
            if raw[i] == '"' { i++; }
            text.push(raw[i]);
            i++;
        }
        return val_text(text[..]);
    }
    if raw[0] == '#' { return val_err(raw); }
    if name_start(raw[0]) { return val_bool(raw.len == 4); }
    let signed = raw[0] == '-' || raw[0] == '+';
    let number,ok = parse_f64_strict(if signed { trim(raw[1..]) } else { raw });
    if !ok { return val_err("#NUM!"); }
    return val_num(if raw[0] == '-' { -number } else { number });
}
