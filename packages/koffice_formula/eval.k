// Pure deterministic K Spreadsheet Formula Lexer, Parser, Dependency Evaluator,
// Structured Reference Resolver & Incremental Calculation Session.
// Zero host IO/UI dependencies; aligned with crates/office/formula-parser & web-kernel.
namespace formula;
import std;
import math;
import fmt;
import koffice_policy;
import .types;
import .enterprise_funcs;

struct CellEntry {
    sheet: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    has_formula: bool = false,
    formula_off: i64 = 0,
    formula_len: i64 = 0,
    cached: Value = Value { .. },
    state: i64 = 0, // 0=clean, 1=evaluating, 2=done, 3=dirty
    is_spill_child: bool = false,
    spill_owner_row: i64 = -1,
    spill_owner_col: i64 = -1,
}

struct NamedRangeDef {
    name: u8[..64] = "",
    expr: u8[..128] = "",
}

struct TableDef {
    sheet: i64 = 0,
    name: u8[..64] = "",
    start_row: i64 = 0,
    end_row: i64 = 0,
    start_col: i64 = 0,
    end_col: i64 = 0,
    header_row: bool = true,
    totals_row: bool = false,
    col_names_off: i64 = 0,
    col_names_len: i64 = 0, // '\n'-separated column names
}

root struct Workbook {
    sheet_names: u8[>..] = [],     // '\n'-separated sheet names
    sheet_count: i64 = 0,
    formulas: u8[>..] = [],
    cells: CellEntry[>..] = [],
    // O(1) open-addressed sparse hash index: (sheet, row, col) -> cell index (-1 = empty)
    hash_keys: i64[>..] = [],
    hash_vals: i64[>..] = [],
    tables: TableDef[>..] = [],
    table_cols: u8[>..] = [],
    named_ranges: NamedRangeDef[>..] = [],
    recalc_count: i64 = 0,
}

fn cell_hash_key(sheet: i64, row: i64, col: i64) -> i64 {
    return ((sheet & 0xFFFF) << 36) | ((row & 0xFFFFF) << 16) | (col & 0xFFFF);
}

fn mix_hash_slot(k: i64, mask: i64) -> i64 {
    var h = k;
    h = (h ^ ((h >> 33) & 0x7FFFFFFF)) * 0x45D9F3B;
    h = h ^ ((h >> 16) & 0xFFFFFFFF);
    return (if h < 0 { -h } else { h }) & mask;
}

fn hash_index_rehash(wb: Workbook&, new_cap: i64) {
    wb.hash_keys.clear();
    wb.hash_vals.clear();
    wb.hash_keys.resize(new_cap, -1);
    wb.hash_vals.resize(new_cap, -1);
    let mask = new_cap - 1;
    for i in wb.cells.len {
        let c = wb.cells[i];
        let k = cell_hash_key(c.sheet, c.row, c.col);
        var slot = mix_hash_slot(k, mask);
        while wb.hash_vals[slot] != -1 {
            slot = (slot + 1) & mask;
        }
        if policy::hash_slot_bounded(slot, new_cap) {
            wb.hash_keys[slot] = k;
            wb.hash_vals[slot] = i;
        }
    }
}

fn hash_index_insert(wb: Workbook&, sheet: i64, row: i64, col: i64, cell_idx: i64) {
    if wb.hash_vals.len == 0 {
        hash_index_rehash(wb, 256);
        return;
    }
    if wb.cells.len * 2 >= wb.hash_vals.len {
        hash_index_rehash(wb, wb.hash_vals.len * 2);
        return;
    }
    let cap = wb.hash_vals.len;
    let mask = cap - 1;
    let k = cell_hash_key(sheet, row, col);
    var slot = mix_hash_slot(k, mask);
    while wb.hash_vals[slot] != -1 {
        if wb.hash_keys[slot] == k { wb.hash_vals[slot] = cell_idx; return; }
        slot = (slot + 1) & mask;
    }
    if policy::hash_slot_bounded(slot, cap) {
        wb.hash_keys[slot] = k;
        wb.hash_vals[slot] = cell_idx;
    }
}

fn add_named_range(wb: Workbook&, name: const u8[:], expr: const u8[:]) -> bool {
    if name.len == 0 || name.len > 64 || expr.len == 0 || expr.len > 128 { return false; }
    var nr = NamedRangeDef { .. };
    nr.name.append(name);
    nr.expr.append(expr);
    wb.named_ranges.push(nr);
    return true;
}

fn add_sheet(wb: Workbook&, name: const u8[:]) -> i64 {
    if wb.sheet_count > 0 { wb.sheet_names.push('\n'); }
    wb.sheet_names.append(name);
    let idx = wb.sheet_count;
    wb.sheet_count++;
    return idx;
}

fn find_sheet(wb: const Workbook&, name: const u8[:]) -> i64 {
    var idx = 0;
    var start = 0;
    for i in wb.sheet_names.len + 1 {
        if i == wb.sheet_names.len || wb.sheet_names[i] == '\n' {
            if wb.sheet_names[start..i] == name { return idx; }
            idx++;
            start = i + 1;
        }
    }
    return -1;
}

fn find_cell(wb: const Workbook&, sheet: i64, row: i64, col: i64) -> i64 {
    if wb.hash_vals.len > 0 {
        let cap = wb.hash_vals.len;
        let mask = cap - 1;
        let k = cell_hash_key(sheet, row, col);
        var slot = mix_hash_slot(k, mask);
        var probes = 0;
        while probes < cap && wb.hash_vals[slot] != -1 {
            if wb.hash_keys[slot] == k { return wb.hash_vals[slot]; }
            slot = (slot + 1) & mask;
            probes++;
        }
        return -1;
    }
    for c, i in wb.cells {
        if c.sheet == sheet && c.row == row && c.col == col { return i; }
    }
    return -1;
}

fn set_cell_value(wb: Workbook&, sheet: i64, row: i64, col: i64, v: Value) -> bool {
    if !policy::spreadsheet_coord_ok(row, col) || sheet < 0 || sheet >= wb.sheet_count { return false; }
    let idx = find_cell(wb, sheet, row, col);
    if idx >= 0 {
        var c = wb.cells[idx];
        c.has_formula = false;
        c.cached = v;
        c.state = 2;
        wb.cells[idx] = c;
        return true;
    }
    if wb.cells.len >= MAX_CELLS { return false; }
    let new_idx = wb.cells.len;
    wb.cells.push(CellEntry { sheet: sheet, row: row, col: col, has_formula: false, cached: v, state: 2, .. });
    hash_index_insert(wb, sheet, row, col, new_idx);
    return true;
}

fn set_cell_formula(wb: Workbook&, sheet: i64, row: i64, col: i64, expr: const u8[:]) -> bool {
    if !policy::spreadsheet_coord_ok(row, col) || sheet < 0 || sheet >= wb.sheet_count || expr.len == 0 || expr.len > 8192 {
        return false;
    }
    let clean = if expr[0] == '=' { expr[1..] } else { expr };
    let off = wb.formulas.len;
    wb.formulas.append(clean);
    let idx = find_cell(wb, sheet, row, col);
    if idx >= 0 {
        var c = wb.cells[idx];
        c.has_formula = true;
        c.formula_off = off;
        c.formula_len = clean.len;
        c.state = 3;
        wb.cells[idx] = c;
        return true;
    }
    if wb.cells.len >= MAX_CELLS { return false; }
    let new_idx = wb.cells.len;
    wb.cells.push(CellEntry {
        sheet: sheet, row: row, col: col,
        has_formula: true, formula_off: off, formula_len: clean.len,
        cached: val_blank(), state: 3,
    });
    hash_index_insert(wb, sheet, row, col, new_idx);
    return true;
}

fn register_table(wb: Workbook&, sheet: i64, name: const u8[:], r0: i64, r1: i64, c0: i64, c1: i64, header: bool, totals: bool, cols_nl: const u8[:]) -> bool {
    if name.len == 0 || name.len > 64 { return false; }
    var td = TableDef {
        sheet: sheet, start_row: r0, end_row: r1, start_col: c0, end_col: c1,
        header_row: header, totals_row: totals,
        col_names_off: wb.table_cols.len, col_names_len: cols_nl.len, ..
    };
    td.name.append(name);
    wb.table_cols.append(cols_nl);
    wb.tables.push(td);
    return true;
}

// Parse A1 reference like "A1", "$B$12", returns (row, col, ok) 0-based.
fn parse_a1(s: const u8[:]) -> i64, i64, bool {
    var i = 0;
    if i < s.len && s[i] == '$' { i++; }
    var col: i64 = 0;
    var col_digits = 0;
    while i < s.len {
        let ch = s[i];
        if ch >= 'A' && ch <= 'Z' { col = col * 26 + (ch - 'A') + 1; col_digits++; i++; }
        else if ch >= 'a' && ch <= 'z' { col = col * 26 + (ch - 'a') + 1; col_digits++; i++; }
        else { break; }
        if col > MAX_COLS { return 0, 0, false; }
    }
    if col_digits == 0 { return 0, 0, false; }
    if i < s.len && s[i] == '$' { i++; }
    if i >= s.len { return 0, 0, false; }
    var row: i64 = 0;
    while i < s.len {
        let ch = s[i];
        if ch >= '0' && ch <= '9' { row = row * 10 + (ch - '0'); i++; }
        else { return 0, 0, false; }
        if row > MAX_ROWS { return 0, 0, false; }
    }
    if row < 1 { return 0, 0, false; }
    return row - 1, col - 1, true;
}

// Resolve structured reference like Sales[Quantity] or Sales[[#Data],[Price]] into (sheet, r0, r1, c0, c1, ok).
fn resolve_structured_ref(wb: const Workbook&, expr: const u8[:]) -> i64, i64, i64, i64, i64, bool {
    let lb = find(expr, "[");
    if lb <= 0 || !ends_with(expr, "]") { return 0, 0, 0, 0, 0, false; }
    let tname = expr[..lb];
    var inner = expr[lb + 1..expr.len - 1];
    // Handle [[#Data],[ColName]]
    if starts_with(inner, "[#Data],[") && ends_with(inner, "]") {
        inner = inner[9..inner.len - 1];
    } else if starts_with(inner, "[") && ends_with(inner, "]") {
        inner = inner[1..inner.len - 1];
    }
    for td in wb.tables {
        if td.name[..] != tname { continue; }
        let cols = wb.table_cols[td.col_names_off..td.col_names_off + td.col_names_len];
        var cidx = 0;
        var start = 0;
        for i in cols.len + 1 {
            if i == cols.len || cols[i] == '\n' {
                if cols[start..i] == inner {
                    var dr0 = td.start_row;
                    if td.header_row { dr0 += 1; }
                    var dr1 = td.end_row;
                    if td.totals_row { dr1 -= 1; }
                    let col = td.start_col + cidx;
                    return td.sheet, dr0, dr1, col, col, true;
                }
                cidx++;
                start = i + 1;
            }
        }
    }
    return 0, 0, 0, 0, 0, false;
}

// Parse any spreadsheet range selector (`A1:B10`, `Sheet!A1:B10`, `'Sheet Name'!A1:B10`,
// single cell `A1`, or structured `Table[Col]`) into (sheet, r0, r1, c0, c1, ok).
fn parse_range_bounds(wb: const Workbook&, raw: const u8[:], default_sheet: i64) -> i64, i64, i64, i64, i64, bool {
    let s = trim(raw);
    if s.len == 0 { return 0, 0, 0, 0, 0, false; }
    if find(s, "[") >= 0 {
        return resolve_structured_ref(wb, s);
    }
    var ts = default_sheet;
    var rest = s;
    let bang = find(s, "!");
    if bang > 0 {
        var sn = trim(s[..bang]);
        if sn.len >= 2 && sn[0] == '\'' && sn[sn.len - 1] == '\'' { sn = sn[1..sn.len - 1]; }
        ts = find_sheet(wb, sn);
        if ts < 0 { return 0, 0, 0, 0, 0, false; }
        rest = trim(s[bang + 1..]);
    }
    let colon = find(rest, ":");
    if colon > 0 {
        let r0, c0, ok0 = parse_a1(trim(rest[..colon]));
        let r1, c1, ok1 = parse_a1(trim(rest[colon + 1..]));
        if !ok0 || !ok1 { return 0, 0, 0, 0, 0, false; }
        return ts, min(r0, r1), max(r0, r1), min(c0, c1), max(c0, c1), true;
    }
    let r, c, ok = parse_a1(rest);
    if !ok { return 0, 0, 0, 0, 0, false; }
    return ts, r, r, c, c, true;
}

struct EvalCtx {
    pos: i64 = 0,
    sheet: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    depth: i64 = 0,
}

fn skip_ws(src: const u8[:], ctx: EvalCtx&) {
    while ctx.pos < src.len && (src[ctx.pos] == ' ' || src[ctx.pos] == '\t' || src[ctx.pos] == '\r' || src[ctx.pos] == '\n') {
        ctx.pos++;
    }
}

fn to_number(v: Value) -> f64, bool {
    if v.kind == VAL_NUMBER { return v.num, true; }
    if v.kind == VAL_BOOL { return if v.flag { 1.0 } else { 0.0 }, true; }
    if v.kind == VAL_BLANK { return 0.0, true; }
    if v.kind == VAL_TEXT {
        let n, ok = parse_f64_strict(trim(v.text[..]));
        if ok && is_finite(n) { return n, true; }
    }
    return 0.0, false;
}

fn to_bool(v: Value) -> bool, bool {
    if v.kind == VAL_BOOL { return v.flag, true; }
    if v.kind == VAL_NUMBER { return v.num != 0.0, true; }
    if v.kind == VAL_BLANK { return false, true; }
    return false, false;
}

recursive fn eval_cell_index(wb: Workbook&, idx: i64, depth: i64) -> Value {
    if !policy::formula_depth_ok(depth) { return val_err("#REF!"); }
    if idx < 0 || idx >= wb.cells.len { return val_blank(); }
    let c = wb.cells[idx];
    if !c.has_formula || c.state == 2 { return c.cached; }
    if c.state == 1 {
        var mut_c = wb.cells[idx];
        mut_c.cached = val_err("#CIRC!");
        mut_c.state = 2;
        wb.cells[idx] = mut_c;
        return mut_c.cached;
    }
    var mark = wb.cells[idx];
    mark.state = 1;
    wb.cells[idx] = mark;

    var fbuf: u8[..1024] = [];
    let flen = min(c.formula_len, 1024);
    fbuf.append(wb.formulas[c.formula_off..c.formula_off + flen]);
    var ctx = EvalCtx { pos: 0, sheet: c.sheet, row: c.row, col: c.col, depth: depth + 1 };
    let res = parse_cmp(wb, fbuf[..], ctx);

    var done = wb.cells[idx];
    done.cached = res;
    done.state = 2;
    wb.cells[idx] = done;
    wb.recalc_count++;
    return res;
}

recursive fn eval_coord(wb: Workbook&, sheet: i64, row: i64, col: i64, depth: i64) -> Value {
    let idx = find_cell(wb, sheet, row, col);
    if idx < 0 { return val_blank(); }
    return eval_cell_index(wb, idx, depth);
}

fn upper_ascii(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    for ch in s {
        if ch >= 'a' && ch <= 'z' { out.push(ch - 32); }
        else { out.push(ch); }
    }
    return out;
}

fn lower_ascii(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    for ch in s {
        if ch >= 'A' && ch <= 'Z' { out.push(ch + 32); }
        else { out.push(ch); }
    }
    return out;
}

recursive fn parse_cmp(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    var left = parse_concat(wb, src, ctx);
    skip_ws(src, ctx);
    if ctx.pos < src.len {
        var op = 0; // 1:=, 2:<>, 3:<, 4:<=, 5:>, 6:>=
        if ctx.pos + 1 < src.len && src[ctx.pos] == '<' && src[ctx.pos + 1] == '>' { op = 2; ctx.pos += 2; }
        else if ctx.pos + 1 < src.len && src[ctx.pos] == '<' && src[ctx.pos + 1] == '=' { op = 4; ctx.pos += 2; }
        else if ctx.pos + 1 < src.len && src[ctx.pos] == '>' && src[ctx.pos + 1] == '=' { op = 6; ctx.pos += 2; }
        else if src[ctx.pos] == '=' { op = 1; ctx.pos += 1; }
        else if src[ctx.pos] == '<' { op = 3; ctx.pos += 1; }
        else if src[ctx.pos] == '>' { op = 5; ctx.pos += 1; }
        if op > 0 {
            let right = parse_concat(wb, src, ctx);
            if left.kind == VAL_ERROR { return left; }
            if right.kind == VAL_ERROR { return right; }
            let ln, lok = to_number(left);
            let rn, rok = to_number(right);
            if lok && rok {
                if op == 1 { return val_bool(ln == rn); }
                if op == 2 { return val_bool(ln != rn); }
                if op == 3 { return val_bool(ln < rn); }
                if op == 4 { return val_bool(ln <= rn); }
                if op == 5 { return val_bool(ln > rn); }
                return val_bool(ln >= rn);
            }
            let eq = left.text[..] == right.text[..];
            if op == 1 { return val_bool(eq); }
            if op == 2 { return val_bool(!eq); }
            return val_err("#VALUE!");
        }
    }
    return left;
}

recursive fn parse_concat(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    var left = parse_add(wb, src, ctx);
    loop {
        skip_ws(src, ctx);
        if ctx.pos >= src.len || src[ctx.pos] != '&' { break; }
        ctx.pos++;
        let right = parse_add(wb, src, ctx);
        if left.kind == VAL_ERROR { return left; }
        if right.kind == VAL_ERROR { return right; }
        var out: u8[>..] = [];
        format_val(left, out);
        format_val(right, out);
        left = val_text(out[..]);
    }
    return left;
}

fn format_val(v: Value, out: u8[>..]&) {
    if v.kind == VAL_TEXT || v.kind == VAL_ERROR { out.append(v.text[..]); }
    else if v.kind == VAL_BOOL { out.append(if v.flag { "TRUE" } else { "FALSE" }); }
    else if v.kind == VAL_NUMBER {
        if v.num == floor(v.num) && v.num >= -9e15 && v.num <= 9e15 { format(out, v.num as i64); }
        else { format(out, v.num); }
    }
}

recursive fn parse_add(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    var left = parse_mul(wb, src, ctx);
    loop {
        skip_ws(src, ctx);
        if ctx.pos >= src.len || (src[ctx.pos] != '+' && src[ctx.pos] != '-') { break; }
        let op = src[ctx.pos];
        ctx.pos++;
        let right = parse_mul(wb, src, ctx);
        if left.kind == VAL_ERROR { return left; }
        if right.kind == VAL_ERROR { return right; }
        let a, ok1 = to_number(left);
        let b, ok2 = to_number(right);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        left = val_num(if op == '+' { a + b } else { a - b });
    }
    return left;
}

recursive fn parse_mul(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    var left = parse_pow(wb, src, ctx);
    loop {
        skip_ws(src, ctx);
        if ctx.pos >= src.len || (src[ctx.pos] != '*' && src[ctx.pos] != '/') { break; }
        let op = src[ctx.pos];
        ctx.pos++;
        let right = parse_pow(wb, src, ctx);
        if left.kind == VAL_ERROR { return left; }
        if right.kind == VAL_ERROR { return right; }
        let a, ok1 = to_number(left);
        let b, ok2 = to_number(right);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        if op == '/' {
            if b == 0.0 { return val_err("#DIV/0!"); }
            left = val_num(a / b);
        } else {
            left = val_num(a * b);
        }
    }
    return left;
}

recursive fn parse_pow(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    var left = parse_unary(wb, src, ctx);
    skip_ws(src, ctx);
    if ctx.pos < src.len && src[ctx.pos] == '^' {
        ctx.pos++;
        let right = parse_pow(wb, src, ctx);
        if left.kind == VAL_ERROR { return left; }
        if right.kind == VAL_ERROR { return right; }
        let a, ok1 = to_number(left);
        let b, ok2 = to_number(right);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        return val_num(pow(a, b));
    }
    return left;
}

recursive fn parse_unary(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    skip_ws(src, ctx);
    if ctx.pos < src.len && (src[ctx.pos] == '-' || src[ctx.pos] == '+') {
        let neg = src[ctx.pos] == '-';
        ctx.pos++;
        let v = parse_unary(wb, src, ctx);
        if v.kind == VAL_ERROR { return v; }
        let n, ok = to_number(v);
        if !ok { return val_err("#VALUE!"); }
        return val_num(if neg { -n } else { n });
    }
    var v = parse_primary(wb, src, ctx);
    skip_ws(src, ctx);
    if ctx.pos < src.len && src[ctx.pos] == '%' {
        ctx.pos++;
        let n, ok = to_number(v);
        if !ok { return val_err("#VALUE!"); }
        v = val_num(n / 100.0);
    }
    return v;
}

// Collect numeric values from a single argument expression (handles A1:B5, Table[Col], or scalar expr).
recursive fn collect_arg_values(wb: Workbook&, arg_src: const u8[:], sheet: i64, depth: i64, out: Value[..256]&) -> bool {
    let t = trim(arg_src);
    if t.len == 0 { return true; }
    // Structured reference
    if find(t, "[") > 0 && ends_with(t, "]") && find(t, "(") < 0 {
        let ts, r0, r1, c0, c1, ok = resolve_structured_ref(wb, t);
        if ok {
            var r = r0;
            while r <= r1 {
                var c = c0;
                while c <= c1 {
                    if out.len < 256 { out.push(eval_coord(wb, ts, r, c, depth)); }
                    c++;
                }
                r++;
            }
            return true;
        }
    }
    // Range A1:B5 or Sheet!A1:B5
    let colon = find(t, ":");
    if colon > 0 && find(t, "(") < 0 && find(t, "\"") < 0 {
        var target_sheet = sheet;
        var lhs = t[..colon];
        let rhs = t[colon + 1..];
        let bang = find(lhs, "!");
        if bang > 0 {
            var sn = lhs[..bang];
            if starts_with(sn, "'") && ends_with(sn, "'") && sn.len >= 2 { sn = sn[1..sn.len - 1]; }
            target_sheet = find_sheet(wb, sn);
            if target_sheet < 0 { if out.len < 256 { out.push(val_err("#REF!")); } return true; }
            lhs = lhs[bang + 1..];
        }
        let r0, c0, ok0 = parse_a1(lhs);
        let r1, c1, ok1 = parse_a1(rhs);
        if ok0 && ok1 {
            let ra = min(r0, r1); let rb = max(r0, r1);
            let ca = min(c0, c1); let cb = max(c0, c1);
            if (rb - ra + 1) * (cb - ca + 1) > 256 { if out.len < 256 { out.push(val_err("#REF!")); } return true; }
            var r = ra;
            while r <= rb {
                var c = ca;
                while c <= cb {
                    if out.len < 256 { out.push(eval_coord(wb, target_sheet, r, c, depth)); }
                    c++;
                }
                r++;
            }
            return true;
        }
    }
    var sub = EvalCtx { pos: 0, sheet: sheet, depth: depth };
    if out.len < 256 { out.push(parse_cmp(wb, t, sub)); }
    return true;
}

fn ascii_lower_byte(ch: u8) -> u8 {
    return if ch >= 'A' && ch <= 'Z' { ch + 32 } else { ch };
}

// Wildcard matcher supporting '*' (any sequence), '?' (single char), '~*' / '~?' escapes (case-insensitive).
fn wildcard_match(text: const u8[:], pat: const u8[:]) -> bool {
    var ti = 0; var pi = 0;
    var star_p = -1; var star_t = 0;
    while ti < text.len {
        if pi < pat.len && pat[pi] == '~' && pi + 1 < pat.len {
            if ascii_lower_byte(text[ti]) == ascii_lower_byte(pat[pi + 1]) {
                ti++; pi += 2; continue;
            }
        } else if pi < pat.len && pat[pi] == '*' {
            star_p = pi;
            star_t = ti;
            pi++;
            continue;
        } else if pi < pat.len && (pat[pi] == '?' || ascii_lower_byte(pat[pi]) == ascii_lower_byte(text[ti])) {
            ti++; pi++; continue;
        }
        if star_p >= 0 {
            pi = star_p + 1;
            star_t++;
            ti = star_t;
        } else {
            return false;
        }
    }
    while pi < pat.len && pat[pi] == '*' { pi++; }
    return pi == pat.len;
}

// Evaluate Excel SUMIF/COUNTIF/AVERAGEIF criteria against a cell Value.
fn criteria_matches(v: Value, crit: Value) -> bool {
    if crit.kind == VAL_NUMBER {
        let n, ok = to_number(v);
        return ok && n == crit.num;
    }
    if crit.kind == VAL_BOOL {
        let b, ok = to_bool(v);
        return ok && b == crit.flag;
    }
    let cs = crit.text[..];
    var op = 0; // 1:=, 2:<>, 3:<, 4:<=, 5:>, 6:>=
    var rhs = cs;
    if starts_with(cs, ">=") { op = 6; rhs = cs[2..]; }
    else if starts_with(cs, "<=") { op = 4; rhs = cs[2..]; }
    else if starts_with(cs, "<>") { op = 2; rhs = cs[2..]; }
    else if starts_with(cs, ">") { op = 5; rhs = cs[1..]; }
    else if starts_with(cs, "<") { op = 3; rhs = cs[1..]; }
    else if starts_with(cs, "=") { op = 1; rhs = cs[1..]; }

    if op >= 1 {
        let rn, rok = parse_f64_strict(trim(rhs));
        let vn, vok = to_number(v);
        if rok && vok {
            if op == 1 { return vn == rn; }
            if op == 2 { return vn != rn; }
            if op == 3 { return vn < rn; }
            if op == 4 { return vn <= rn; }
            if op == 5 { return vn > rn; }
            return vn >= rn;
        }
        var vt: u8[..256] = "";
        if v.kind == VAL_TEXT { vt.append(v.text[..]); }
        let m = wildcard_match(vt[..], rhs);
        return if op == 2 { !m } else if op == 1 { m } else { false };
    }
    let rn, rok = parse_f64_strict(trim(cs));
    if rok {
        let vn, vok = to_number(v);
        return vok && vn == rn;
    }
    var vt: u8[..256] = "";
    if v.kind == VAL_TEXT { vt.append(v.text[..]); }
    return wildcard_match(vt[..], cs);
}

recursive fn eval_function(wb: Workbook&, fname: const u8[:], raw_args: const u8[:], sheet: i64, cur_row: i64, cur_col: i64, depth: i64) -> Value {
    var fn_u: u8[..32] = [];
    for ch in fname {
        if fn_u.len >= 32 { break; }
        if ch >= 'a' && ch <= 'z' { fn_u.push(ch - 32); }
        else { fn_u.push(ch); }
    }
    let name = fn_u[..];
    // Split top-level comma-separated argument slices
    var starts: i64[..32] = [];
    var ends: i64[..32] = [];
    var arg_start = 0;
    var pdepth = 0;
    var bdepth = 0;
    var in_q = false;
    var i = 0;
    while i < raw_args.len {
        let ch = raw_args[i];
        if in_q {
            if ch == '"' { in_q = false; }
        } else {
            if ch == '"' { in_q = true; }
            else if ch == '(' { pdepth++; }
            else if ch == ')' { pdepth--; }
            else if ch == '[' { bdepth++; }
            else if ch == ']' { bdepth--; }
            else if ch == ',' && pdepth == 0 && bdepth == 0 {
                if starts.len < 32 { starts.push(arg_start); ends.push(i); }
                arg_start = i + 1;
            }
        }
        i++;
    }
    if trim(raw_args).len > 0 && starts.len < 32 {
        starts.push(arg_start);
        ends.push(raw_args.len);
    }

    if name == "IF" {
        if starts.len < 2 || starts.len > 3 { return val_err("#VALUE!"); }
        var c0 = EvalCtx { pos: 0, sheet: sheet, depth: depth };
        let cond = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if cond.kind == VAL_ERROR { return cond; }
        let truth, ok = to_bool(cond);
        if !ok { return val_err("#VALUE!"); }
        if truth {
            var c1 = EvalCtx { pos: 0, sheet: sheet, depth: depth };
            return parse_cmp(wb, raw_args[starts[1]..ends[1]], c1);
        }
        if starts.len == 3 {
            var c2 = EvalCtx { pos: 0, sheet: sheet, depth: depth };
            return parse_cmp(wb, raw_args[starts[2]..ends[2]], c2);
        }
        return val_bool(false);
    }
    if name == "IFERROR" {
        if starts.len != 2 { return val_err("#VALUE!"); }
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let primary = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if primary.kind != VAL_ERROR { return primary; }
        var c1 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        return parse_cmp(wb, raw_args[starts[1]..ends[1]], c1);
    }
    if name == "IFNA" {
        if starts.len != 2 { return val_err("#VALUE!"); }
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let primary = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if !(primary.kind == VAL_ERROR && primary.text[..] == "#N/A") { return primary; }
        var c1 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        return parse_cmp(wb, raw_args[starts[1]..ends[1]], c1);
    }
    if name == "IFS" {
        if starts.len < 2 || starts.len % 2 != 0 { return val_err("#VALUE!"); }
        var pi = 0;
        while pi < starts.len {
            var cc = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            let cond = parse_cmp(wb, raw_args[starts[pi]..ends[pi]], cc);
            if cond.kind == VAL_ERROR { return cond; }
            let tr, ok = to_bool(cond);
            if !ok { return val_err("#VALUE!"); }
            if tr {
                var cv = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
                return parse_cmp(wb, raw_args[starts[pi + 1]..ends[pi + 1]], cv);
            }
            pi += 2;
        }
        return val_err("#N/A");
    }
    if name == "SWITCH" {
        if starts.len < 3 { return val_err("#VALUE!"); }
        var ce = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let expr_v = parse_cmp(wb, raw_args[starts[0]..ends[0]], ce);
        if expr_v.kind == VAL_ERROR { return expr_v; }
        var pi = 1;
        while pi + 1 < starts.len {
            var ck = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            let kv = parse_cmp(wb, raw_args[starts[pi]..ends[pi]], ck);
            if ef_val_eq(expr_v, kv) {
                var cr = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
                return parse_cmp(wb, raw_args[starts[pi + 1]..ends[pi + 1]], cr);
            }
            pi += 2;
        }
        if pi < starts.len {
            var cd = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            return parse_cmp(wb, raw_args[starts[pi]..ends[pi]], cd);
        }
        return val_err("#N/A");
    }
    if name == "ROWS" && starts.len == 1 {
        let _, r0, r1, _, _, ok = parse_range_bounds(wb, raw_args[starts[0]..ends[0]], sheet);
        return if ok { val_num(r1 - r0 + 1) } else { val_num(1.0) };
    }
    if name == "COLUMNS" && starts.len == 1 {
        let _, _, _, c0, c1, ok = parse_range_bounds(wb, raw_args[starts[0]..ends[0]], sheet);
        return if ok { val_num(c1 - c0 + 1) } else { val_num(1.0) };
    }
    if name == "VLOOKUP" && (starts.len == 3 || starts.len == 4) {
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let needle = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if needle.kind == VAL_ERROR { return needle; }
        let ts, r0, r1, col0, col1, okr = parse_range_bounds(wb, raw_args[starts[1]..ends[1]], sheet);
        if !okr { return val_err("#REF!"); }
        var c2 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let ci_v = parse_cmp(wb, raw_args[starts[2]..ends[2]], c2);
        let cif, okci = to_number(ci_v);
        let col_idx = floor(cif) as i64;
        if !okci || !policy::lookup_col_index_valid(col_idx, col1 - col0 + 1) { return val_err("#REF!"); }
        var approx = true;
        if starts.len == 4 {
            var c3 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            let av = parse_cmp(wb, raw_args[starts[3]..ends[3]], c3);
            let ab, oka = to_bool(av);
            if oka { approx = ab; }
        }
        var best_row = -1;
        var r = r0;
        while r <= r1 {
            let key_v = eval_coord(wb, ts, r, col0, depth);
            if ef_val_eq(key_v, needle) {
                return eval_coord(wb, ts, r, col0 + col_idx - 1, depth);
            }
            if approx && needle.kind == VAL_NUMBER && key_v.kind == VAL_NUMBER && key_v.num <= needle.num {
                best_row = r;
            }
            r++;
        }
        if approx && best_row >= 0 { return eval_coord(wb, ts, best_row, col0 + col_idx - 1, depth); }
        return val_err("#N/A");
    }
    if name == "HLOOKUP" && (starts.len == 3 || starts.len == 4) {
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let needle = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if needle.kind == VAL_ERROR { return needle; }
        let ts, r0, r1, col0, col1, okr = parse_range_bounds(wb, raw_args[starts[1]..ends[1]], sheet);
        if !okr { return val_err("#REF!"); }
        var c2 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let ri_v = parse_cmp(wb, raw_args[starts[2]..ends[2]], c2);
        let rif, okri = to_number(ri_v);
        let row_idx = floor(rif) as i64;
        if !okri || !policy::lookup_col_index_valid(row_idx, r1 - r0 + 1) { return val_err("#REF!"); }
        var col = col0;
        while col <= col1 {
            let key_v = eval_coord(wb, ts, r0, col, depth);
            if ef_val_eq(key_v, needle) {
                return eval_coord(wb, ts, r0 + row_idx - 1, col, depth);
            }
            col++;
        }
        return val_err("#N/A");
    }
    if name == "XLOOKUP" && (starts.len >= 3 && starts.len <= 5) {
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let needle = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if needle.kind == VAL_ERROR { return needle; }
        let ls, lr0, lr1, lc0, lc1, okl = parse_range_bounds(wb, raw_args[starts[1]..ends[1]], sheet);
        let rs, rr0, rr1, rc0, rc1, okr = parse_range_bounds(wb, raw_args[starts[2]..ends[2]], sheet);
        if !okl || !okr { return val_err("#REF!"); }
        let is_vert = (lr1 - lr0) >= (lc1 - lc0);
        let n = if is_vert { lr1 - lr0 + 1 } else { lc1 - lc0 + 1 };
        for k in n {
            let kv = if is_vert { eval_coord(wb, ls, lr0 + k, lc0, depth) } else { eval_coord(wb, ls, lr0, lc0 + k, depth) };
            if ef_val_eq(kv, needle) {
                return if is_vert { eval_coord(wb, rs, rr0 + k, rc0, depth) } else { eval_coord(wb, rs, rr0, rc0 + k, depth) };
            }
        }
        if starts.len >= 4 {
            var c3 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            return parse_cmp(wb, raw_args[starts[3]..ends[3]], c3);
        }
        return val_err("#N/A");
    }
    if name == "INDEX" && (starts.len == 2 || starts.len == 3) {
        let ts, r0, r1, c0, c1, okr = parse_range_bounds(wb, raw_args[starts[0]..ends[0]], sheet);
        if !okr { return val_err("#REF!"); }
        var cr = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let rf, ok1 = to_number(parse_cmp(wb, raw_args[starts[1]..ends[1]], cr));
        if !ok1 { return val_err("#VALUE!"); }
        var ri = floor(rf) as i64;
        var ci: i64 = 1;
        if starts.len == 3 {
            var cc = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            let cf, ok2 = to_number(parse_cmp(wb, raw_args[starts[2]..ends[2]], cc));
            if !ok2 { return val_err("#VALUE!"); }
            ci = floor(cf) as i64;
        } else if r0 == r1 && c1 > c0 {
            // 1D horizontal range INDEX(A1:D1, 3)
            ci = ri; ri = 1;
        }
        if ri < 1 || ci < 1 || r0 + ri - 1 > r1 || c0 + ci - 1 > c1 { return val_err("#REF!"); }
        return eval_coord(wb, ts, r0 + ri - 1, c0 + ci - 1, depth);
    }
    if name == "MATCH" && (starts.len == 2 || starts.len == 3) {
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let needle = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        if needle.kind == VAL_ERROR { return needle; }
        let ts, r0, r1, col0, col1, okr = parse_range_bounds(wb, raw_args[starts[1]..ends[1]], sheet);
        if !okr { return val_err("#REF!"); }
        var mtype: i64 = 1;
        if starts.len == 3 {
            var c2 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            let mf, okm = to_number(parse_cmp(wb, raw_args[starts[2]..ends[2]], c2));
            if okm { mtype = floor(mf) as i64; }
        }
        let is_vert = (r1 - r0) >= (col1 - col0);
        let n = if is_vert { r1 - r0 + 1 } else { col1 - col0 + 1 };
        var best = -1;
        for k in n {
            let v = if is_vert { eval_coord(wb, ts, r0 + k, col0, depth) } else { eval_coord(wb, ts, r0, col0 + k, depth) };
            if ef_val_eq(v, needle) { return val_num(k + 1); }
            if mtype == 1 && needle.kind == VAL_NUMBER && v.kind == VAL_NUMBER && v.num <= needle.num { best = k + 1; }
            if mtype == -1 && needle.kind == VAL_NUMBER && v.kind == VAL_NUMBER && v.num >= needle.num { best = k + 1; }
        }
        if mtype != 0 && best > 0 { return val_num(best); }
        return val_err("#N/A");
    }
    if (name == "SUMIFS" || name == "AVERAGEIFS" || name == "MAXIFS" || name == "MINIFS") && starts.len >= 3 && starts.len % 2 == 1 {
        let ts, sr0, sr1, sc0, sc1, oks = parse_range_bounds(wb, raw_args[starts[0]..ends[0]], sheet);
        if !oks { return val_err("#VALUE!"); }
        let rows = sr1 - sr0 + 1;
        let cols = sc1 - sc0 + 1;
        let npairs = (starts.len - 1) / 2;
        if npairs > 8 { return val_err("#VALUE!"); }
        var cr_s: i64[..8] = []; var cr_r0: i64[..8] = []; var cr_c0: i64[..8] = [];
        var cr_vals: Value[..8] = [];
        for pi in npairs {
            let cs, r0, _, c0, _, okc = parse_range_bounds(wb, raw_args[starts[1 + pi * 2]..ends[1 + pi * 2]], sheet);
            if !okc { return val_err("#VALUE!"); }
            var cc = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            cr_s.push(cs); cr_r0.push(r0); cr_c0.push(c0);
            cr_vals.push(parse_cmp(wb, raw_args[starts[2 + pi * 2]..ends[2 + pi * 2]], cc));
        }
        var acc: f64 = 0.0;
        var cnt: i64 = 0;
        var has_ext = false;
        var ext: f64 = 0.0;
        for dr in rows {
            for dc in cols {
                var all_ok = true;
                for pi in npairs {
                    let cv = eval_coord(wb, cr_s[pi], cr_r0[pi] + dr, cr_c0[pi] + dc, depth);
                    if !criteria_matches(cv, cr_vals[pi]) { all_ok = false; break; }
                }
                if all_ok {
                    let sv = eval_coord(wb, ts, sr0 + dr, sc0 + dc, depth);
                    if sv.kind == VAL_NUMBER {
                        acc += sv.num;
                        cnt++;
                        if !has_ext { ext = sv.num; has_ext = true; }
                        else if name == "MAXIFS" && sv.num > ext { ext = sv.num; }
                        else if name == "MINIFS" && sv.num < ext { ext = sv.num; }
                    }
                }
            }
        }
        if name == "SUMIFS" { return val_num(acc); }
        if name == "AVERAGEIFS" { return if cnt == 0 { val_err("#DIV/0!") } else { val_num(acc / cnt) }; }
        return val_num(if has_ext { ext } else { 0.0 });
    }
    if name == "COUNTIFS" && starts.len >= 2 && starts.len % 2 == 0 {
        let npairs = starts.len / 2;
        if npairs > 8 { return val_err("#VALUE!"); }
        let s0, r0a, r1a, c0a, c1a, ok0 = parse_range_bounds(wb, raw_args[starts[0]..ends[0]], sheet);
        if !ok0 { return val_err("#VALUE!"); }
        let rows = r1a - r0a + 1;
        let cols = c1a - c0a + 1;
        var cr_s: i64[..8] = []; var cr_r0: i64[..8] = []; var cr_c0: i64[..8] = [];
        var cr_vals: Value[..8] = [];
        for pi in npairs {
            let cs, r0, _, c0, _, okc = parse_range_bounds(wb, raw_args[starts[pi * 2]..ends[pi * 2]], sheet);
            if !okc { return val_err("#VALUE!"); }
            var cc = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            cr_s.push(cs); cr_r0.push(r0); cr_c0.push(c0);
            cr_vals.push(parse_cmp(wb, raw_args[starts[pi * 2 + 1]..ends[pi * 2 + 1]], cc));
        }
        var cnt: i64 = 0;
        for dr in rows {
            for dc in cols {
                var all_ok = true;
                for pi in npairs {
                    let cv = eval_coord(wb, cr_s[pi], cr_r0[pi] + dr, cr_c0[pi] + dc, depth);
                    if !criteria_matches(cv, cr_vals[pi]) { all_ok = false; break; }
                }
                if all_ok { cnt++; }
            }
        }
        return val_num(cnt);
    }
    if name == "SUMPRODUCT" && starts.len >= 1 && starts.len <= 8 {
        let s0, r0a, r1a, c0a, c1a, ok0 = parse_range_bounds(wb, raw_args[starts[0]..ends[0]], sheet);
        if !ok0 { return val_err("#VALUE!"); }
        let rows = r1a - r0a + 1;
        let cols = c1a - c0a + 1;
        var rs: i64[..8] = []; var rr0: i64[..8] = []; var rc0: i64[..8] = [];
        for ai in starts.len {
            let s, r0, r1, c0, c1, ok = parse_range_bounds(wb, raw_args[starts[ai]..ends[ai]], sheet);
            if !ok || (r1 - r0 + 1) != rows || (c1 - c0 + 1) != cols { return val_err("#VALUE!"); }
            rs.push(s); rr0.push(r0); rc0.push(c0);
        }
        var total: f64 = 0.0;
        for dr in rows {
            for dc in cols {
                var prod: f64 = 1.0;
                for ai in starts.len {
                    let v = eval_coord(wb, rs[ai], rr0[ai] + dr, rc0[ai] + dc, depth);
                    if v.kind == VAL_ERROR { return v; }
                    let nv = if v.kind == VAL_NUMBER { v.num } else { 0.0 };
                    prod *= nv;
                }
                total += prod;
            }
        }
        return val_num(total);
    }
    if name == "PI" {
        if starts.len != 0 { return val_err("#VALUE!"); }
        return val_num(3.141592653589793);
    }
    if name == "NA" {
        return val_err("#N/A");
    }
    if name == "ROW" {
        if starts.len == 0 { return val_num(cur_row + 1); }
        let r_arg = trim(raw_args[starts[0]..ends[0]]);
        let rr, _, okr = parse_a1(r_arg);
        if okr { return val_num(rr + 1); }
        return val_err("#VALUE!");
    }
    if name == "COLUMN" {
        if starts.len == 0 { return val_num(cur_col + 1); }
        let c_arg = trim(raw_args[starts[0]..ends[0]]);
        let _, cc, okc = parse_a1(c_arg);
        if okc { return val_num(cc + 1); }
        return val_err("#VALUE!");
    }
    if name == "SUMIF" || name == "COUNTIF" || name == "AVERAGEIF" {
        if (name == "COUNTIF" && starts.len != 2) || (name != "COUNTIF" && (starts.len < 2 || starts.len > 3)) {
            return val_err("#VALUE!");
        }
        var crit_vals: Value[..256] = [];
        collect_arg_values(wb, raw_args[starts[0]..ends[0]], sheet, depth, crit_vals);
        var cc = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let crit = parse_cmp(wb, raw_args[starts[1]..ends[1]], cc);
        if crit.kind == VAL_ERROR { return crit; }
        var sum_vals: Value[..256] = [];
        if starts.len == 3 {
            collect_arg_values(wb, raw_args[starts[2]..ends[2]], sheet, depth, sum_vals);
        } else {
            for v in crit_vals { if sum_vals.len < 256 { sum_vals.push(v); } }
        }
        var total = 0.0;
        var matched = 0;
        var num_cnt = 0;
        for idx in crit_vals.len {
            if criteria_matches(crit_vals[idx], crit) {
                matched++;
                if idx < sum_vals.len && sum_vals[idx].kind == VAL_NUMBER {
                    total += sum_vals[idx].num;
                    num_cnt++;
                }
            }
        }
        if name == "COUNTIF" { return val_num(matched); }
        if name == "SUMIF" { return val_num(total); }
        if num_cnt == 0 { return val_err("#DIV/0!"); }
        return val_num(total / num_cnt);
    }
    if name == "SUBTOTAL" {
        if starts.len < 2 { return val_err("#VALUE!"); }
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let code_v = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        let code_f, okc = to_number(code_v);
        if !okc { return val_err("#VALUE!"); }
        let code = floor(code_f) as i64;
        if !policy::subtotal_code_valid(code) { return val_err("#VALUE!"); }
        let base_fn = if code > 100 { code - 100 } else { code };
        var svals: Value[..256] = [];
        var ai = 1;
        while ai < starts.len {
            collect_arg_values(wb, raw_args[starts[ai]..ends[ai]], sheet, depth, svals);
            ai++;
        }
        for v in svals { if v.kind == VAL_ERROR { return v; } }
        if base_fn == 9 {
            var t = 0.0; for v in svals { if v.kind == VAL_NUMBER { t += v.num; } } return val_num(t);
        }
        if base_fn == 1 {
            var t = 0.0; var n = 0;
            for v in svals { if v.kind == VAL_NUMBER { t += v.num; n++; } }
            return if n == 0 { val_err("#DIV/0!") } else { val_num(t / n) };
        }
        if base_fn == 2 {
            var n = 0; for v in svals { if v.kind == VAL_NUMBER { n++; } } return val_num(n);
        }
        if base_fn == 3 {
            var n = 0; for v in svals { if v.kind != VAL_BLANK { n++; } } return val_num(n);
        }
        if base_fn == 4 {
            var f = false; var b = 0.0;
            for v in svals { if v.kind == VAL_NUMBER && (!f || v.num > b) { b = v.num; f = true; } }
            return val_num(if f { b } else { 0.0 });
        }
        if base_fn == 5 {
            var f = false; var b = 0.0;
            for v in svals { if v.kind == VAL_NUMBER && (!f || v.num < b) { b = v.num; f = true; } }
            return val_num(if f { b } else { 0.0 });
        }
        if base_fn == 6 {
            var p = 1.0; var n = 0;
            for v in svals { if v.kind == VAL_NUMBER { p *= v.num; n++; } }
            return val_num(if n > 0 { p } else { 0.0 });
        }
        return val_err("#VALUE!");
    }
    if name == "SEQUENCE" {
        if starts.len < 1 || starts.len > 4 { return val_err("#VALUE!"); }
        var c0 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
        let rv = parse_cmp(wb, raw_args[starts[0]..ends[0]], c0);
        let rn, okr = to_number(rv);
        if !okr || rn < 1.0 { return val_err("#VALUE!"); }
        var st_val = 1.0;
        if starts.len >= 3 {
            var c2 = EvalCtx { pos: 0, sheet: sheet, row: cur_row, col: cur_col, depth: depth };
            let sv = parse_cmp(wb, raw_args[starts[2]..ends[2]], c2);
            let sn, oks = to_number(sv);
            if oks { st_val = sn; }
        }
        return val_num(st_val); // Origin cell value; full matrix materialized by recalculate_with_spill!
    }
    if name == "TRANSPOSE" {
        if starts.len != 1 { return val_err("#VALUE!"); }
        var tvals: Value[..256] = [];
        collect_arg_values(wb, raw_args[starts[0]..ends[0]], sheet, depth, tvals);
        return if tvals.len > 0 { tvals[0] } else { val_blank() };
    }

    // Collect expanded values across all args
    var vals: Value[..256] = [];
    for a in starts.len {
        collect_arg_values(wb, raw_args[starts[a]..ends[a]], sheet, depth, vals);
    }
    if name != "ISERROR" && name != "ISNA" && name != "ISBLANK" && name != "ISNUMBER" && name != "ISTEXT" && name != "ISNONTEXT" && name != "ISLOGICAL" && name != "TYPE" {
        for v in vals { if v.kind == VAL_ERROR { return v; } }
    }

    if name == "SUM" {
        var total = 0.0;
        for v in vals { if v.kind == VAL_NUMBER { total += v.num; } }
        return val_num(total);
    }
    if name == "AVERAGE" {
        var total = 0.0;
        var cnt = 0;
        for v in vals { if v.kind == VAL_NUMBER { total += v.num; cnt++; } }
        if cnt == 0 { return val_err("#DIV/0!"); }
        return val_num(total / cnt);
    }
    if name == "COUNT" {
        var cnt = 0;
        for v in vals { if v.kind == VAL_NUMBER { cnt++; } }
        return val_num(cnt);
    }
    if name == "COUNTA" {
        var cnt = 0;
        for v in vals { if v.kind != VAL_BLANK { cnt++; } }
        return val_num(cnt);
    }
    if name == "MIN" {
        var found = false;
        var best = 0.0;
        for v in vals {
            if v.kind == VAL_NUMBER {
                if !found || v.num < best { best = v.num; found = true; }
            }
        }
        return val_num(if found { best } else { 0.0 });
    }
    if name == "MAX" {
        var found = false;
        var best = 0.0;
        for v in vals {
            if v.kind == VAL_NUMBER {
                if !found || v.num > best { best = v.num; found = true; }
            }
        }
        return val_num(if found { best } else { 0.0 });
    }
    if name == "ABS" && vals.len == 1 {
        let n, ok = to_number(vals[0]);
        return if ok { val_num(if n < 0.0 { -n } else { n }) } else { val_err("#VALUE!") };
    }
    if name == "SQRT" && vals.len == 1 {
        let n, ok = to_number(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        if n < 0.0 { return val_err("#NUM!"); }
        return val_num(sqrt(n));
    }
    if name == "POWER" && vals.len == 2 {
        let a, ok1 = to_number(vals[0]);
        let b, ok2 = to_number(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        return val_num(pow(a, b));
    }
    if name == "MOD" && vals.len == 2 {
        let a, ok1 = to_number(vals[0]);
        let b, ok2 = to_number(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        if b == 0.0 { return val_err("#DIV/0!"); }
        let q = floor(a / b);
        return val_num(a - b * q);
    }
    if name == "ROUND" && vals.len == 2 {
        let n, ok1 = to_number(vals[0]);
        let d, ok2 = to_number(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let factor = pow(10.0, d);
        return val_num(floor(n * factor + 0.5) / factor);
    }
    if name == "AND" {
        for v in vals { let b, ok = to_bool(v); if !ok || !b { return val_bool(false); } }
        return val_bool(vals.len > 0);
    }
    if name == "OR" {
        for v in vals { let b, ok = to_bool(v); if ok && b { return val_bool(true); } }
        return val_bool(false);
    }
    if name == "NOT" && vals.len == 1 {
        let b, ok = to_bool(vals[0]);
        return if ok { val_bool(!b) } else { val_err("#VALUE!") };
    }
    if name == "LEN" && vals.len == 1 {
        var buf: u8[>..] = [];
        format_val(vals[0], buf);
        return val_num(buf.len);
    }
    if name == "UPPER" && vals.len == 1 {
        var buf: u8[>..] = []; format_val(vals[0], buf);
        let u = upper_ascii(buf[..]);
        return val_text(u[..]);
    }
    if name == "LOWER" && vals.len == 1 {
        var buf: u8[>..] = []; format_val(vals[0], buf);
        let l = lower_ascii(buf[..]);
        return val_text(l[..]);
    }
    if name == "TRIM" && vals.len == 1 {
        var buf: u8[>..] = []; format_val(vals[0], buf);
        return val_text(trim(buf[..]));
    }
    if name == "LEFT" && (vals.len == 1 || vals.len == 2) {
        var buf: u8[..256] = "";
        var tmp: u8[>..] = []; format_val(vals[0], tmp);
        buf.append(tmp[..min(tmp.len, 256)]);
        var n: i64 = 1;
        if vals.len == 2 {
            let nf, okn = to_number(vals[1]);
            if !okn || nf < 0.0 { return val_err("#VALUE!"); }
            n = floor(nf) as i64;
        }
        return val_text(buf[..min(n, buf.len)]);
    }
    if name == "RIGHT" && (vals.len == 1 || vals.len == 2) {
        var buf: u8[..256] = "";
        var tmp: u8[>..] = []; format_val(vals[0], tmp);
        buf.append(tmp[..min(tmp.len, 256)]);
        var n: i64 = 1;
        if vals.len == 2 {
            let nf, okn = to_number(vals[1]);
            if !okn || nf < 0.0 { return val_err("#VALUE!"); }
            n = floor(nf) as i64;
        }
        let take = min(n, buf.len);
        return val_text(buf[buf.len - take..]);
    }
    if name == "MID" && vals.len == 3 {
        var buf: u8[..256] = "";
        var tmp: u8[>..] = []; format_val(vals[0], tmp);
        buf.append(tmp[..min(tmp.len, 256)]);
        let sf, ok1 = to_number(vals[1]);
        let cf, ok2 = to_number(vals[2]);
        if !ok1 || !ok2 || sf < 1.0 || cf < 0.0 { return val_err("#VALUE!"); }
        let st = (floor(sf) as i64) - 1;
        let cnt = floor(cf) as i64;
        if st >= buf.len { return val_text(""); }
        return val_text(buf[st..min(st + cnt, buf.len)]);
    }
    if name == "CONCAT" || name == "CONCATENATE" {
        var buf: u8[>..] = [];
        for v in vals { format_val(v, buf); }
        return val_text(buf[..]);
    }
    return eval_enterprise_func(name, vals[..]);
}

recursive fn parse_primary(wb: Workbook&, src: const u8[:], ctx: EvalCtx&) -> Value {
    if !policy::formula_depth_ok(ctx.depth) { return val_err("#REF!"); }
    skip_ws(src, ctx);
    if ctx.pos >= src.len { return val_err("#VALUE!"); }
    let ch = src[ctx.pos];

    // Parenthesized expression
    if ch == '(' {
        ctx.pos++;
        ctx.depth++;
        let inner = parse_cmp(wb, src, ctx);
        ctx.depth--;
        skip_ws(src, ctx);
        if ctx.pos < src.len && src[ctx.pos] == ')' { ctx.pos++; }
        return inner;
    }

    // String literal
    if ch == '"' {
        ctx.pos++;
        var out: u8[>..] = [];
        while ctx.pos < src.len {
            if src[ctx.pos] == '"' {
                if ctx.pos + 1 < src.len && src[ctx.pos + 1] == '"' {
                    out.push('"');
                    ctx.pos += 2;
                } else {
                    ctx.pos++;
                    break;
                }
            } else {
                out.push(src[ctx.pos]);
                ctx.pos++;
            }
        }
        return val_text(out[..]);
    }

    // Numeric literal
    if (ch >= '0' && ch <= '9') || ch == '.' {
        let start = ctx.pos;
        while ctx.pos < src.len && ((src[ctx.pos] >= '0' && src[ctx.pos] <= '9') || src[ctx.pos] == '.') { ctx.pos++; }
        let n, ok = parse_f64_strict(src[start..ctx.pos]);
        return if ok { val_num(n) } else { val_err("#VALUE!") };
    }

    // Quoted sheet reference 'Sheet Name'!A1
    if ch == '\'' {
        ctx.pos++;
        let s0 = ctx.pos;
        while ctx.pos < src.len && src[ctx.pos] != '\'' { ctx.pos++; }
        let sname = src[s0..ctx.pos];
        if ctx.pos + 1 >= src.len || src[ctx.pos + 1] != '!' { return val_err("#REF!"); }
        ctx.pos += 2;
        let a0 = ctx.pos;
        while ctx.pos < src.len && (ascii::is_alnum(src[ctx.pos]) || src[ctx.pos] == '$') { ctx.pos++; }
        let ts = find_sheet(wb, sname);
        let r, c, ok = parse_a1(src[a0..ctx.pos]);
        if ts < 0 || !ok { return val_err("#REF!"); }
        return eval_coord(wb, ts, r, c, ctx.depth);
    }

    // Identifier: TRUE/FALSE, Function(...), Sheet!A1, Table[Col], or A1 cell reference
    let start = ctx.pos;
    while ctx.pos < src.len && (ascii::is_alnum(src[ctx.pos]) || src[ctx.pos] == '_' || src[ctx.pos] == '$') {
        ctx.pos++;
    }
    let ident = src[start..ctx.pos];
    if ident.len == 0 { return val_err("#VALUE!"); }

    // Function call
    if ctx.pos < src.len && src[ctx.pos] == '(' {
        ctx.pos++;
        let arg_start = ctx.pos;
        var pd = 1;
        var in_q = false;
        while ctx.pos < src.len && pd > 0 {
            let c = src[ctx.pos];
            if in_q { if c == '"' { in_q = false; } }
            else {
                if c == '"' { in_q = true; }
                else if c == '(' { pd++; }
                else if c == ')' { pd--; }
            }
            if pd > 0 { ctx.pos++; }
        }
        let arg_end = ctx.pos;
        if ctx.pos < src.len && src[ctx.pos] == ')' { ctx.pos++; }
        return eval_function(wb, ident, src[arg_start..arg_end], ctx.sheet, ctx.row, ctx.col, ctx.depth + 1);
    }

    // Cross-sheet ref Sheet!A1
    if ctx.pos < src.len && src[ctx.pos] == '!' {
        ctx.pos++;
        let a0 = ctx.pos;
        while ctx.pos < src.len && (ascii::is_alnum(src[ctx.pos]) || src[ctx.pos] == '$') { ctx.pos++; }
        let ts = find_sheet(wb, ident);
        let r, c, ok = parse_a1(src[a0..ctx.pos]);
        if ts < 0 || !ok { return val_err("#REF!"); }
        return eval_coord(wb, ts, r, c, ctx.depth);
    }

    // Structured table reference
    if ctx.pos < src.len && src[ctx.pos] == '[' {
        var bd = 0;
        while ctx.pos < src.len {
            if src[ctx.pos] == '[' { bd++; }
            else if src[ctx.pos] == ']' { bd--; if bd == 0 { ctx.pos++; break; } }
            ctx.pos++;
        }
        let ts, r0, r1, c0, c1, ok = resolve_structured_ref(wb, src[start..ctx.pos]);
        if !ok { return val_err("#REF!"); }
        return eval_coord(wb, ts, r0, c0, ctx.depth);
    }

    var u: u8[..16] = [];
    for ch in ident {
        if u.len >= 16 { break; }
        if ch >= 'a' && ch <= 'z' { u.push(ch - 32); } else { u.push(ch); }
    }
    if u[..] == "TRUE" { return val_bool(true); }
    if u[..] == "FALSE" { return val_bool(false); }

    // Check workbook Named Ranges before A1 parse
    for nr in wb.named_ranges {
        if nr.name[..] == ident {
            var nbuf: u8[..128] = "";
            nbuf.append(nr.expr[..]);
            var nctx = EvalCtx { pos: 0, sheet: ctx.sheet, row: ctx.row, col: ctx.col, depth: ctx.depth + 1 };
            return parse_cmp(wb, nbuf[..], nctx);
        }
    }

    let r, c, ok = parse_a1(ident);
    if ok { return eval_coord(wb, ctx.sheet, r, c, ctx.depth); }
    return val_err("#NAME?");
}

// Clear stale spill children owned by (owner_r, owner_c) on sheet.
fn clear_spill_children(wb: Workbook&, sheet: i64, owner_r: i64, owner_c: i64) {
    for i in wb.cells.len {
        let c = wb.cells[i];
        if c.sheet == sheet && c.is_spill_child && c.spill_owner_row == owner_r && c.spill_owner_col == owner_c {
            var mut_c = c;
            mut_c.cached = val_blank();
            mut_c.is_spill_child = false;
            mut_c.spill_owner_row = -1;
            mut_c.spill_owner_col = -1;
            wb.cells[i] = mut_c;
        }
    }
}

// Apply dynamic array spill for SEQUENCE(rows[, cols[, start[, step]]]) & TRANSPOSE(A1:B2).
// Atomic: checks ALL destination cells for non-blank user-owned values BEFORE writing;
// if obstructed, writes #SPILL! on origin cell and NEVER overwrites user cells!
fn materialize_spills(wb: Workbook&) {
    let ncells = wb.cells.len;
    for i in ncells {
        let c = wb.cells[i];
        if !c.has_formula { continue; }
        let fexpr = trim(wb.formulas[c.formula_off..c.formula_off + c.formula_len]);
        var head: u8[..16] = "";
        for ch in fexpr {
            if head.len >= 16 || ch == '(' { break; }
            if ch >= 'a' && ch <= 'z' { head.push(ch - 32); } else { head.push(ch); }
        }
        if head[..] == "SEQUENCE" {
            let lp = find(fexpr, "(");
            let rp = find(fexpr, ")");
            if lp < 0 || rp <= lp { continue; }
            let args = fexpr[lp + 1..rp];
            // Parse up to 4 numeric args: rows, cols, start, step
            var nums: f64[..4] = [];
            var p = 0;
            while p <= args.len && nums.len < 4 {
                var e = p;
                while e < args.len && args[e] != ',' { e++; }
                let nv, ok = parse_f64_strict(trim(args[p..e]));
                if ok { nums.push(nv); }
                if e >= args.len { break; }
                p = e + 1;
            }
            if nums.len == 0 { continue; }
            let rows = floor(nums[0]) as i64;
            let cols = if nums.len >= 2 { floor(nums[1]) as i64 } else { 1 };
            let start_v = if nums.len >= 3 { nums[2] } else { 1.0 };
            let step_v = if nums.len >= 4 { nums[3] } else { 1.0 };
            clear_spill_children(wb, c.sheet, c.row, c.col);
            if !policy::spill_range_fits_grid(c.row, c.col, rows, cols) || rows * cols > 256 {
                var err_c = wb.cells[i]; err_c.cached = val_err("#CALC!"); wb.cells[i] = err_c;
                continue;
            }
            // Phase 1: check obstruction on all target cells other than origin (0, 0)
            var obstructed = false;
            for dr in rows {
                for dc in cols {
                    if dr == 0 && dc == 0 { continue; }
                    let ti = find_cell(wb, c.sheet, c.row + dr, c.col + dc);
                    if ti >= 0 && !wb.cells[ti].is_spill_child && (wb.cells[ti].has_formula || wb.cells[ti].cached.kind != VAL_BLANK) {
                        obstructed = true;
                    }
                }
            }
            if obstructed {
                var sc = wb.cells[i]; sc.cached = val_err("#SPILL!"); wb.cells[i] = sc;
                continue;
            }
            // Phase 2: write matrix cleanly
            var k = 0;
            for dr in rows {
                for dc in cols {
                    let v = val_num(start_v + step_v * k);
                    if dr == 0 && dc == 0 {
                        var oc = wb.cells[i]; oc.cached = v; wb.cells[i] = oc;
                    } else {
                        set_cell_value(wb, c.sheet, c.row + dr, c.col + dc, v);
                        let ti = find_cell(wb, c.sheet, c.row + dr, c.col + dc);
                        if ti >= 0 {
                            var sc = wb.cells[ti];
                            sc.is_spill_child = true;
                            sc.spill_owner_row = c.row;
                            sc.spill_owner_col = c.col;
                            wb.cells[ti] = sc;
                        }
                    }
                    k++;
                }
            }
        } else if head[..] == "TRANSPOSE" {
            let lp = find(fexpr, "(");
            let rp = find(fexpr, ")");
            if lp < 0 || rp <= lp { continue; }
            let rng = trim(fexpr[lp + 1..rp]);
            let colon = find(rng, ":");
            if colon <= 0 { continue; }
            let r0, c0, ok0 = parse_a1(rng[..colon]);
            let r1, c1, ok1 = parse_a1(rng[colon + 1..]);
            if !ok0 || !ok1 { continue; }
            let ra = min(r0, r1); let rb = max(r0, r1);
            let ca = min(c0, c1); let cb = max(c0, c1);
            let src_rows = rb - ra + 1;
            let src_cols = cb - ca + 1;
            let dst_rows = src_cols;
            let dst_cols = src_rows;
            clear_spill_children(wb, c.sheet, c.row, c.col);
            if !policy::spill_range_fits_grid(c.row, c.col, dst_rows, dst_cols) || dst_rows * dst_cols > 256 { continue; }
            var obstructed = false;
            for dr in dst_rows {
                for dc in dst_cols {
                    if dr == 0 && dc == 0 { continue; }
                    let ti = find_cell(wb, c.sheet, c.row + dr, c.col + dc);
                    if ti >= 0 && !wb.cells[ti].is_spill_child && (wb.cells[ti].has_formula || wb.cells[ti].cached.kind != VAL_BLANK) {
                        obstructed = true;
                    }
                }
            }
            if obstructed {
                var sc = wb.cells[i]; sc.cached = val_err("#SPILL!"); wb.cells[i] = sc;
                continue;
            }
            for sr in src_rows {
                for sc in src_cols {
                    let si = find_cell(wb, c.sheet, ra + sr, ca + sc);
                    let v = if si >= 0 { wb.cells[si].cached } else { val_blank() };
                    let dr = sc; let dc = sr;
                    if dr == 0 && dc == 0 {
                        var oc = wb.cells[i]; oc.cached = v; wb.cells[i] = oc;
                    } else {
                        set_cell_value(wb, c.sheet, c.row + dr, c.col + dc, v);
                        let ti = find_cell(wb, c.sheet, c.row + dr, c.col + dc);
                        if ti >= 0 {
                            var child = wb.cells[ti];
                            child.is_spill_child = true;
                            child.spill_owner_row = c.row;
                            child.spill_owner_col = c.col;
                            wb.cells[ti] = child;
                        }
                    }
                }
            }
        }
    }
}

fn recalculate_with_spill(wb: Workbook&) -> i64 {
    let n = recalculate_all(wb);
    materialize_spills(wb);
    return n;
}

// Recalculate all formula cells in the workbook (dependency-ordered via memoized DFS).
fn recalculate_all(wb: Workbook&) -> i64 {
    wb.recalc_count = 0;
    for i in wb.cells.len {
        if wb.cells[i].has_formula {
            var c = wb.cells[i];
            c.state = 3;
            wb.cells[i] = c;
        }
    }
    for i in wb.cells.len {
        if wb.cells[i].has_formula && wb.cells[i].state != 2 {
            eval_cell_index(wb, i, 0);
        }
    }
    return wb.recalc_count;
}
