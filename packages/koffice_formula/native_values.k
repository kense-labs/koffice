// Native recalculation compares typed scalars. Existing direct formula API
// clients retain their UTF-16 string positions and coercion rules.
namespace formula;
import std;
import koffice_grapheme;
import .types;

fn formula_characters(text: const u8[:], native: bool) -> i64 {
    if !native { return grapheme::utf16_len(text); }
    var count = 0;
    each_utf8(text) { cp => count++; }
    return count;
}

fn formula_boundary(text: const u8[:], offset: i64, native: bool) -> i64 {
    if !native { return grapheme::utf16_to_byte_offset(text,offset); }
    var count = 0;
    for ch,i in text {
        if ch < 128 || ch >= 192 {
            if count == offset { return i; }
            count++;
        }
    }
    return if count == offset { text.len } else { -1 };
}

fn compare_native(left: const Value&, right: const Value&) -> i64 {
    if left.kind != right.kind {
        if left.kind <= VAL_NUMBER && right.kind <= VAL_NUMBER && left.num == 0 && right.num == 0 { return 0; }
        return left.kind-right.kind;
    }
    if left.kind == VAL_TEXT {
        for i in min(left.text.len,right.text.len) {
            let a = left.text[i];
            let b = right.text[i];
            let l: i64 = if a >= 'A' && a <= 'Z' { a+32 } else { a };
            let r: i64 = if b >= 'A' && b <= 'Z' { b+32 } else { b };
            if l != r { return l-r; }
        }
        return left.text.len-right.text.len;
    }
    if left.num == right.num { return 0; }
    return if left.num < right.num { -1 } else { 1 };
}

// SUM, MIN, MAX, AVERAGE and COUNT coerce scalar arguments separately
// from worksheet references, whose non-number values are ignored.
fn aggregate_scalar(value: Value, count_only: bool) -> Value {
    if value.kind == VAL_BOOL { return val_num(if value.flag { 1.0 } else { 0.0 }); }
    if value.kind == VAL_TEXT {
        let n,ok = parse_flt(value.text[..]);
        if ok && is_finite(n) { return val_num(n); }
        if !count_only { return val_err("#VALUE!"); }
    }
    return value;
}

fn scalar_aggregate(name: const u8[:]) -> bool {
    return name == "SUM" || name == "MIN" || name == "MAX" ||
           name == "AVERAGE" || name == "COUNT" || name == "COUNTA";
}

struct Aggregate {
    n: i64 = 0,
    total: f64 = 0.0,
    minimum: f64 = 0.0,
    maximum: f64 = 0.0,
}

fn accumulate(acc: Aggregate&, name: const u8[:], v: const Value&, reference: bool) -> bool {
    if name == "COUNTA" {
        if v.kind != VAL_BLANK { acc.n++; }
        return true;
    }
    if v.kind == VAL_ERROR { return reference && name == "COUNT"; }
    if v.kind == VAL_NUMBER {
        if acc.n == 0 || v.num < acc.minimum { acc.minimum = v.num; }
        if acc.n == 0 || v.num > acc.maximum { acc.maximum = v.num; }
        acc.n++;
        acc.total += v.num;
    }
    return true;
}

fn aggregate_result(acc: Aggregate, name: const u8[:]) -> Value {
    if name == "SUM" { return val_num(acc.total); }
    if name == "MAX" { return val_num(acc.maximum); }
    if name == "MIN" { return val_num(acc.minimum); }
    if name == "AVERAGE" { return if acc.n > 0 { val_num(acc.total/acc.n) } else { val_err("#DIV/0!") }; }
    return val_num(acc.n);
}
