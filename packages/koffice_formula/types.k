// Shared Formula Value & Grid Limit Types (Layer 1 Pure).
namespace formula;
import std;
import math;

const MAX_ROWS: i64 = 1048576;
const MAX_COLS: i64 = 16384;
const MAX_CELLS: i64 = 100000;
const MAX_DEPTH: i64 = 64;

const VAL_BLANK: i64 = 0;
const VAL_NUMBER: i64 = 1;
const VAL_TEXT: i64 = 2;
const VAL_BOOL: i64 = 3;
const VAL_ERROR: i64 = 4;

struct Value {
    kind: i64 = VAL_BLANK,
    num: f64 = 0.0,
    flag: bool = false,
    text: u8[..256] = "",
}

fn val_blank() -> Value { return Value { kind: VAL_BLANK, .. }; }

fn val_num(n: f64) -> Value {
    if !is_finite(n) { return val_err("#NUM!"); }
    return Value { kind: VAL_NUMBER, num: n, .. };
}

fn val_bool(b: bool) -> Value {
    return Value { kind: VAL_BOOL, flag: b, num: if b { 1.0 } else { 0.0 }, .. };
}

fn val_text(s: const u8[:]) -> Value {
    var v = Value { kind: VAL_TEXT, .. };
    let n = min(s.len, 256);
    v.text.append(s[..n]);
    return v;
}

fn val_err(code: const u8[:]) -> Value {
    var v = Value { kind: VAL_ERROR, .. };
    let n = min(code.len, 256);
    v.text.append(code[..n]);
    return v;
}

// Strict IEEE-754 decimal float parser (handles leading fractional zeros like 0.05, 0.001, and scientific notation 1.5e-4).
fn parse_f64_strict(s_in: const u8[:]) -> f64, bool {
    let s = trim(s_in);
    if s.len == 0 { return 0.0, false; }
    var pos: i64 = 0;
    var neg = false;
    if s[pos] == '+' { pos++; }
    else if s[pos] == '-' { neg = true; pos++; }
    if pos >= s.len { return 0.0, false; }
    var val: f64 = 0.0;
    var digits: i64 = 0;
    var seen_dot = false;
    var frac_scale: f64 = 1.0;
    while pos < s.len {
        let c = s[pos];
        if c >= '0' && c <= '9' {
            let d: f64 = c - '0';
            digits++;
            if !seen_dot {
                val = val * 10.0 + d;
            } else {
                frac_scale *= 0.1;
                val += d * frac_scale;
            }
            pos++;
        } else if c == '.' && !seen_dot {
            seen_dot = true;
            pos++;
        } else {
            break;
        }
    }
    if digits == 0 { return 0.0, false; }
    var exp10: i64 = 0;
    if pos < s.len && (s[pos] == 'e' || s[pos] == 'E') {
        pos++;
        var eneg = false;
        if pos < s.len && s[pos] == '+' { pos++; }
        else if pos < s.len && s[pos] == '-' { eneg = true; pos++; }
        var edigits: i64 = 0;
        while pos < s.len && s[pos] >= '0' && s[pos] <= '9' {
            if exp10 < 1000 { exp10 = exp10 * 10 + (s[pos] - '0'); }
            edigits++;
            pos++;
        }
        if edigits == 0 { return 0.0, false; }
        if eneg { exp10 = -exp10; }
    }
    if pos != s.len { return 0.0, false; }
    if exp10 != 0 { val *= pow(10.0, exp10); }
    if neg { val = -val; }
    if !is_finite(val) { return 0.0, false; }
    return val, true;
}
