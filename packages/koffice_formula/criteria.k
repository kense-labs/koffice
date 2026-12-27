// Native SUMIF, COUNTIF and AVERAGEIF require a typed criterion and a
// rectangular reference. The formula library's legacy wildcard API is separate.
namespace formula;
import std;
import koffice_policy;
import .types;
import .eval;
import .native_values;

fn comparison_prefix(src: const u8[:]) -> i64,i64 {
    if starts_with(src,"<>") { return 2,2; }
    if starts_with(src,"<=") { return 4,2; }
    if starts_with(src,">=") { return 6,2; }
    if starts_with(src,"=") { return 1,1; }
    if starts_with(src,"<") { return 3,1; }
    if starts_with(src,">") { return 5,1; }
    return 0,0;
}

fn comparison_holds(op: i64, order: i64) -> bool {
    return (op == 1 && order == 0) || (op == 2 && order != 0) ||
           (op == 3 && order < 0) || (op == 4 && order <= 0) ||
           (op == 5 && order > 0) || (op == 6 && order >= 0);
}

fn criterion(value: const Value&) -> i64,Value {
    if value.kind != VAL_TEXT { return 1,value; }
    let prefix,start = comparison_prefix(value.text[..]);
    let op = if prefix == 0 { 1 } else { prefix };
    var escaped = false;
    var operand: u8[..MAX_TEXT_BYTES] = [];
    for ch in value.text[start..] {
        if !escaped {
            if ch == '~' { escaped = true; continue; }
            if ch == '*' || ch == '?' { return op,val_err("#VALUE!"); }
        }
        operand.push(ch);
        escaped = false;
    }
    if operand.len == 0 && op == 1 { return op,val_blank(); }
    let number,valid = parse_f64_strict(operand[..]);
    if valid && trim(operand[..]).len == operand.len { return op,val_num(number); }
    return op,val_text(operand[..]);
}

fn criterion_matches(actual: const Value&, op: i64, expected: const Value&) -> bool {
    if actual.kind == VAL_ERROR { return false; }
    if actual.kind == VAL_BLANK && expected.kind == VAL_TEXT {
        return comparison_holds(op,-expected.text.len);
    }
    if actual.kind != expected.kind { return op == 2; }
    return comparison_holds(op,compare_native(actual,expected));
}

recursive fn calculate_if(wb: Workbook&, name: const u8[:], area: const u8[:], condition: const u8[:],
                          amounts: const u8[:], parent: EvalCtx&) -> Value {
    let family = if name == "SUMIF" { 0 } else if name == "COUNTIF" { 1 } else { 2 };
    let sheet,r0,r1,c0,c1,ok = parse_range_bounds(wb,area,parent.sheet);
    let target,top,_,left,_,valid = parse_range_bounds(wb,amounts,parent.sheet);
    if !ok || !valid {
        wb.function_issue = 7+family;
        return val_err("#VALUE!");
    }
    let height = r1-r0+1;
    let width = c1-c0+1;
    if height*width > MAX_CELLS || top+height > MAX_ROWS || left+width > MAX_COLS {
        wb.function_issue = 10;
        return val_err("#VALUE!");
    }
    var ctx = EvalCtx { sheet: parent.sheet, row: parent.row, col: parent.col, depth: parent.depth+1, .. };
    let value = parse_cmp(wb,condition,ctx);
    let op,expected = criterion(value);
    if expected.kind == VAL_ERROR || ctx.shape.rows > 0 {
        if wb.function_issue == 0 { wb.function_issue = 4+family; }
        return val_err("#VALUE!");
    }
    wb.expanded_cells += height*width;
    if !policy::dag_edge_budget_ok(wb.expanded_cells) {
        wb.function_issue = 11;
        return val_err("#VALUE!");
    }
    var acc = Aggregate { .. };
    let blank = val_blank();
    let matches_blank = criterion_matches(blank,op,expected);
    for row in height {
        for col in width {
            let p = find_cell(wb,sheet,r0+row,c0+col);
            if p < 0 {
                if !matches_blank { continue; }
            } else if !criterion_matches(wb.cells[p].cached,op,expected) { continue; }
            if name == "COUNTIF" { acc.n++; continue; }
            let t = find_cell(wb,target,top+row,left+col);
            if t >= 0 && !accumulate(acc,name,wb.cells[t].cached,true) { return wb.cells[t].cached; }
        }
    }
    if name == "AVERAGEIF" { return aggregate_result(acc,"AVERAGE"); }
    if name == "SUMIF" { return aggregate_result(acc,"SUM"); }
    return val_num(acc.n);
}
