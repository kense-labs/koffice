// Stage a rectangular edit before publishing it to the live sparse grid.
// Recalculation belongs to the workspace so undo and replay share one path.
namespace xlsx_range;
import std;
import koffice_xml;
import koffice_formula;
import .ops;

const PASTE: i64 = 0;
const FILL: i64 = 1;
const MAX_CELLS: i64 = 1024;
const MAX_BYTES: i64 = 16384;

struct Field {
    start: i64,
    end: i64,
}

root struct Rectangle {
    bytes: u8[>..] = [],
    fields: Field[>..] = [],
    rows: i64 = 0,
    cols: i64 = 0,
}

fn valid_input(text: const u8[:]) -> bool {
    return text.len <= MAX_BYTES && xml_dom::valid_text(text);
}

// A final line terminator closes the last row. A final tab, in contrast,
// introduces an explicit blank field. Quotes allow literal tabs and newlines.
fn parse_tsv(text: const u8[:], grid: Rectangle&) -> bool {
    if !valid_input(text) { return false; }
    var i = 0;
    var columns = 0;
    loop {
        if grid.fields.len >= MAX_CELLS { return false; }
        let start = grid.bytes.len;
        if i < text.len && text[i] == '"' {
            i++;
            loop {
                if i == text.len { return false; }
                let ch = text[i];
                i++;
                if ch == '"' {
                    if i == text.len || text[i] != '"' { break; }
                    i++;
                }
                if ch == '\r' {
                    if i < text.len && text[i] == '\n' { i++; }
                    grid.bytes.push('\n');
                } else { grid.bytes.push(ch); }
            }
        } else {
            let at = i;
            while i < text.len && text[i] != '\t' && text[i] != '\r' && text[i] != '\n' { i++; }
            grid.bytes.append(text[at..i]);
        }
        grid.fields.push(Field { start: start, end: grid.bytes.len });
        columns++;
        if i < text.len && text[i] == '\t' { i++; continue; }
        if grid.rows == 0 { grid.cols = columns; }
        if columns != grid.cols { return false; }
        columns = 0;
        grid.rows++;
        if i == text.len { return true; }
        if text[i] != '\n' && text[i] != '\r' { return false; }
        if text[i] == '\r' && i + 1 < text.len && text[i + 1] == '\n' { i++; }
        i++;
        if i == text.len { return true; }
    }
}

fn dimensions(text: const u8[:]) -> i64, i64 {
    var grid = Rectangle { .. };
    if !parse_tsv(text,grid) { return 0, 0; }
    return grid.rows, grid.cols;
}

fn word(ch: u8) -> bool {
    return ascii::is_alnum(ch) || ch == '$' || ch == '_' || ch == '.' || ch == '\\' || ch >= 128;
}

fn shift_ref(token: const u8[:], dr: i64, dc: i64, out: u8[>..]&) -> bool {
    let r, c, valid = formula::parse_a1(token);
    if !valid || (dr == 0 && dc == 0) { out.append(token); return true; }
    let fixed_col = token[0] == '$';
    let fixed_row = contains(token[1..], '$');
    let row = if fixed_row { r } else { r + dr };
    let col = if fixed_col { c } else { c + dc };
    if row < 0 || col < 0 || row >= formula::MAX_ROWS || col >= formula::MAX_COLS { return false; }
    if fixed_col { out.push('$'); }
    xlsx_ops::col_to_letters(col, out);
    if fixed_row { out.push('$'); }
    format(out, row + 1);
    return true;
}

// Lex complete identifiers to leave sheet names, scientific notation,
// structured references, strings and functions such as LOG10 untouched.
fn translate(expr: const u8[:], dr: i64, dc: i64, out: u8[>..]&) -> bool {
    out.clear();
    var i = 0;
    while i < expr.len {
        let ch = expr[i];
        let start = i;
        if ch == '"' || ch == '\'' {
            i++;
            loop {
                if i == expr.len { return false; }
                i++;
                if expr[i-1] != ch { continue; }
                if i == expr.len || expr[i] != ch { break; }
                i++;
            }
        } else if ch == '[' {
            var depth = 1;
            i++;
            while depth > 0 && i < expr.len {
                if expr[i] == '[' { depth++; }
                if expr[i] == ']' { depth--; }
                i++;
            }
            if depth != 0 { return false; }
        } else if word(ch) {
            while i < expr.len && word(expr[i]) { i++; }
            if i == expr.len || (expr[i] != '!' && expr[i] != '(' && expr[i] != '[') {
                if !shift_ref(expr[start..i], dr, dc, out) { return false; }
                continue;
            }
        } else { i++; }
        out.append(expr[start..i]);
    }
    return out.len <= 8192;
}

fn stage(tmp: formula::Workbook&, sheet: i64, row: i64, col: i64, value: const u8[:],
    dr: i64, dc: i64, translated: u8[>..]&) -> bool {
    if value.len == 0 { return formula::set_cell_value(tmp,sheet,row,col,formula::val_blank()); }
    if value[0] == '=' {
        let expr = value[1..];
        if trim(expr).len == 0 || expr.len > 8192 || expr[0] == '=' ||
            !translate(expr,dr,dc,translated) { return false; }
        return formula::set_cell_formula(tmp,sheet,row,col,translated[..]);
    }
    if value[0] != '\'' {
        let number, valid = formula::parse_f64_strict(value);
        if valid { return formula::set_cell_value(tmp,sheet,row,col,formula::val_num(number)); }
    }
    let text = if value[0] == '\'' { value[1..] } else { value };
    return text.len <= 256 && formula::set_cell_value(tmp,sheet,row,col,formula::val_text(text));
}

// Rows and columns describe the exact destination rectangle. Fill copies one
// literal or formula from its top-left corner. An empty sample clears it.
fn apply(calc: formula::Workbook&, sheet: i64, row: i64, col: i64,
    rows: i64, cols: i64, mode: i64, text: const u8[:]) -> bool {
    if sheet < 0 || sheet >= calc.sheet_count || rows < 1 || cols < 1 ||
       rows > MAX_CELLS || cols > MAX_CELLS || rows * cols > MAX_CELLS ||
       row < 0 || col < 0 || row > formula::MAX_ROWS - rows || col > formula::MAX_COLS - cols { return false; }
    var grid = Rectangle { .. };
    if mode == PASTE {
        if !parse_tsv(text,grid) || grid.rows != rows || grid.cols != cols { return false; }
    } else if mode == FILL {
        if !valid_input(text) { return false; }
    } else { return false; }

    var tmp = formula::Workbook { sheet_count: calc.sheet_count, .. };
    var translated: u8[>..] = [];
    var indices: i64[>..] = [];
    var count = calc.cells.len;
    for dr in rows {
        for dc in cols {
            let idx = formula::find_cell(calc,sheet,row + dr,col + dc);
            if idx < 0 { count++; }
            else if calc.cells[idx].is_spill_child { return false; }
            if count > formula::MAX_CELLS { return false; }
            indices.push(idx);
            if mode == PASTE {
                let field = grid.fields[dr * cols + dc];
                if !stage(tmp,sheet,row + dr,col + dc,grid.bytes[field.start..field.end],0,0,translated) { return false; }
            } else if !stage(tmp,sheet,row + dr,col + dc,text,dr,dc,translated) { return false; }
        }
    }

    // Each target occurs exactly once. No validation or fallible operation
    // remains after this point. Unrelated cells and formula offsets stay put.
    let base = calc.formulas.len;
    calc.formulas.append(tmp.formulas[..]);
    for prepared, i in tmp.cells {
        var cell = prepared;
        if cell.has_formula { cell.formula_off += base; }
        let index = indices[i];
        if index >= 0 { calc.cells[index] = cell; }
        else {
            calc.cells.push(cell);
            formula::hash_index_insert(calc,sheet,cell.row,cell.col,calc.cells.len - 1);
        }
    }
    return true;
}
