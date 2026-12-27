// Shared Formula Value & Grid Limit Types (Layer 1 Pure).
namespace formula;
import std;
import math;
import text.unicode;

const MAX_ROWS: i64 = 1048576;
const MAX_COLS: i64 = 16384;
const MAX_CELLS: i64 = 100000;
const MAX_DEPTH: i64 = 64;
// Values are copied by the grid. Keep this bound distinct from the SDK's
// input field limit, and never serialize a prefix as a calculated result.
const MAX_TEXT_BYTES: i64 = 2048;

const VAL_BLANK: i64 = 0;
const VAL_NUMBER: i64 = 1;
const VAL_TEXT: i64 = 2;
const VAL_BOOL: i64 = 3;
const VAL_ERROR: i64 = 4;

struct Shape {
    rows: i64 = 0,
    cols: i64 = 0,
}

struct Value {
    kind: i64 = VAL_BLANK,
    num: f64 = 0.0,
    flag: bool = false,
    invalid_text: bool = false,
    text: u8[..MAX_TEXT_BYTES] = "",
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
    if s.len > MAX_TEXT_BYTES || !unicode::valid_utf8(s) { return text_error(); }
    var v = Value { kind: VAL_TEXT, .. };
    v.text.append(s);
    return v;
}

fn text_error() -> Value {
    return Value { kind: VAL_ERROR, text: "#VALUE!", invalid_text: true, .. };
}

fn val_err(code: const u8[:]) -> Value {
    if code.len > MAX_TEXT_BYTES || !unicode::valid_utf8(code) { return text_error(); }
    var v = Value { kind: VAL_ERROR, .. };
    v.text.append(code);
    return v;
}

// Match the standard library's correctly rounded decimal conversion, but
// spreadsheet values exclude NaN, infinities and overflowed exponents.
fn parse_f64_strict(s_in: const u8[:]) -> f64, bool {
    let value,ok = parse_flt(trim(s_in));
    if !ok || !is_finite(value) { return 0.0,false; }
    return value,true;
}
