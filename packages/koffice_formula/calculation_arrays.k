// Only complete array expressions can reserve spill destinations. A staged
// workbook records the children before evaluating downstream formulas.
namespace formula;
import std;
import math;
import koffice_policy;
import .eval;
import .types;

// Direct array producers stream fixed values. General arithmetic still
// reevaluates the expression at each offset and keeps its smaller budget.
const MAX_SPILL_CELLS: i64 = 1024;
const ARRAY_INVALID: const u8[:] = "use.office.spreadsheet_formula_array_invalid";
const SPILL_LIMIT: const u8[:] = "use.office.spreadsheet_formula_spill_limit";

fn array_result(wb: Workbook&, idx: i64, shape: Shape&, spill: i64[>..]&) -> const u8[:] {
    let c = wb.cells[idx];
    let src = trim(wb.formulas[c.formula_off..c.formula_off+c.formula_len]);
    let open = find(src,"(");
    let name = upper_ascii(if open > 0 { src[..open] } else { "" });
    let sequence = name[..] == "SEQUENCE";
    let transpose = name[..] == "TRANSPOSE";
    if !sequence && !transpose && shape.rows == 0 { return ""; }
    let body = if sequence || transpose { src[open+1..src.len-1] } else { src };
    var values: Value[>..] = [];
    var rows = 0;
    var cols = 0;
    let literal = trim(body);
    var cursor = Syntax { .. };
    var constants = ConstantArray { .. };
    let direct = starts_with(literal,"{") && constant_array(literal,cursor,constants) && cursor.pos == literal.len;
    if sequence {
        var args: f64[4] = [1.0,1.0,1.0,1.0];
        var n = 0;
        for arg in split(body,',') {
            let value,ok = parse_f64_strict(arg);
            if n == 4 { return ARRAY_INVALID; }
            if starts_with(trim(arg),"{") {
                var token = Syntax { .. };
                var entry = ConstantArray { .. };
                let raw = trim(arg);
                if !constant_array(raw,token,entry) || entry.items.len != 1 || token.pos != raw.len {
                    wb.cells[idx].cached = val_err("#VALUE!");
                    return "";
                }
                let scalar = constant_value(raw,entry.items[0]);
                let number,valid = to_number(scalar);
                if !valid { wb.cells[idx].cached = if scalar.kind == VAL_ERROR { scalar } else { val_err("#VALUE!") }; return ""; }
                args[n] = number;
            } else if ok { args[n] = value; }
            else {
                let ts,row,last,col,right,valid = parse_range_bounds(wb,arg,c.sheet);
                if !valid || row != last || col != right { return ARRAY_INVALID; }
                let source = find_cell(wb,ts,row,col);
                let input = if source < 0 { val_blank() } else { wb.cells[source].cached };
                let number,numeric = to_number(input);
                if !numeric {
                    wb.cells[idx].cached = if input.kind == VAL_ERROR { input } else { val_err("#VALUE!") };
                    return "";
                }
                args[n] = number;
            }
            n++;
        }
        if args[0] < 1 || args[1] < 1 || floor(args[0]) != args[0] || floor(args[1]) != args[1] {
            wb.cells[idx].cached = val_err("#VALUE!");
            return "";
        }
        if args[0] > MAX_SPILL_CELLS || args[1] > MAX_SPILL_CELLS { return SPILL_LIMIT; }
        rows = args[0] as i64;
        cols = args[1] as i64;
        if rows*cols > MAX_SPILL_CELLS { return SPILL_LIMIT; }
        for i in rows*cols { values.push(val_num(args[2]+args[3]*i)); }
    } else if direct {
        if transpose && constants.items.len == 1 { return ""; }
        rows = if transpose { constants.cols } else { constants.rows };
        cols = if transpose { constants.rows } else { constants.cols };
        for i in constants.items.len {
            let offset = if transpose { (i%cols)*rows+i/cols } else { i };
            let v = constant_value(literal,constants.items[offset]);
            if v.invalid_text { return ARRAY_INVALID; }
            values.push(v);
        }
        shape = Shape { .. };
    } else if transpose {
        let ts,r0,r1,c0,c1,ok = parse_range_bounds(wb,body,c.sheet);
        if !ok { return ARRAY_INVALID; }
        rows = c1-c0+1;
        cols = r1-r0+1;
        if rows*cols > MAX_SPILL_CELLS { return SPILL_LIMIT; }
        for r in rows {
            for col in cols {
                let source = find_cell(wb,ts,r0+col,c0+r);
                values.push(if source < 0 { val_blank() } else { wb.cells[source].cached });
            }
        }
    } else {
        rows = shape.rows;
        cols = shape.cols;
        shape = Shape { .. };
        if rows*cols > 256 { return SPILL_LIMIT; }
        let expression = str(body);
        values.push(c.cached);
        for k in rows*cols {
            if k == 0 { continue; }
            var ctx = EvalCtx { array_row:k/cols,array_col:k%cols,sheet:c.sheet,row:c.row,col:c.col,depth:1,.. };
            let result = parse_cmp(wb,expression[..],ctx);
            if result.invalid_text || wb.invalid_text || wb.function_issue != 0 ||
               ctx.shape.rows > rows || ctx.shape.cols > cols ||
               trim(expression[ctx.pos..]).len > 0 { return ARRAY_INVALID; }
            values.push(result);
        }
    }
    if !policy::spill_range_fits_grid(c.row,c.col,rows,cols) { return SPILL_LIMIT; }
    for k in values.len {
        if k == 0 { continue; }
        let target = find_cell(wb,c.sheet,c.row+k/cols,c.col+k%cols);
        if target >= 0 && wb.cells[target].is_spill_child && wb.cells[target].spill_owner_row == c.row && wb.cells[target].spill_owner_col == c.col { continue; }
        if target >= 0 && (wb.cells[target].has_formula || wb.cells[target].is_spill_child ||
           wb.cells[target].cached.kind != VAL_BLANK) {
            wb.cells[idx].cached = val_err("#SPILL!");
            return "";
        }
    }
    if spill.len + values.len - 1 > MAX_SPILL_CELLS { return SPILL_LIMIT; }
    shape.rows = rows;
    shape.cols = cols;
    wb.cells[idx].cached = values[0];
    for k in values.len {
        if k == 0 { continue; }
        let row = c.row+k/cols;
        let col = c.col+k%cols;
        if !set_cell_value(wb,c.sheet,row,col,values[k]) { return SPILL_LIMIT; }
        let child = find_cell(wb,c.sheet,row,col);
        if child < 0 { return ARRAY_INVALID; }
        wb.cells[child].is_spill_child = true;
        wb.cells[child].spill_owner_row = c.row;
        wb.cells[child].spill_owner_col = c.col;
        spill.push(child);
    }
    return "";
}
