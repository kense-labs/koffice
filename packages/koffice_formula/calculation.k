// Native workbook recalculation uses static references (including all IF
// branches) and executes the earliest ready formula in document order.
namespace formula;
import std;
import koffice_policy;
import .syntax;
import .calculation_arrays;
import .eval;
import .types;
import .native_values;

const CALC_INVALID: const u8[:] = "use.office.spreadsheet_formula_calculation_invalid";
const UNSUPPORTED_FUNCTION: const u8[:] = "use.office.spreadsheet_formula_function_unsupported";
const CALC_LIMIT: const u8[:] = "use.office.spreadsheet_formula_dependency_limit";

struct Link {
    dependent: i64,
    next: i64,
}

root struct Calculation {
    shapes: Shape[>..] = [],
    order: i64[>..] = [],
    spill: i64[>..] = [],
    first: i64[>..] = [],
    degree: i64[>..] = [],
    links: Link[>..] = [],
    ready: i64[>..] = [],
    visits: i64 = 0,
}

fn enqueue(q: i64[>..]&, idx: i64) {
    var i = q.len;
    q.push(idx);
    while i > 0 {
        let parent = (i-1)/2;
        if q[parent] < idx { break; }
        q[i] = q[parent];
        i = parent;
    }
    q[i] = idx;
}

fn dequeue(q: i64[>..]&) -> i64 {
    let head = q[0];
    let last = q[q.len-1];
    q.pop();
    if q.len == 0 { return head; }
    var i = 0;
    while i*2+1 < q.len {
        var child = i*2+1;
        if child+1 < q.len && q[child+1] < q[child] { child++; }
        if last < q[child] { break; }
        q[i] = q[child];
        i = child;
    }
    q[i] = last;
    return head;
}

struct Call {
    function: bool = false,
    count: i64 = 0,
    array: bool = false,
    transpose: bool = false,
    aggregate: bool = false,
    conditional: bool = false,
    criteria: Shape = Shape { .. },
}

fn add_dependency(plan: Calculation&, source: i64, target: i64) {
    plan.links.push(Link { dependent: target, next: plan.first[source] });
    plan.first[source] = plan.links.len-1;
    plan.degree[target]++;
}

fn collect_references(wb: const Workbook&, idx: i64, plan: Calculation&) -> const u8[:] {
    let c = wb.cells[idx];
    let src = trim(wb.formulas[c.formula_off..c.formula_off+c.formula_len]);
    var syntax = Syntax { .. };
    if !check_syntax(src,syntax) { return "use.office.spreadsheet_formula_invalid"; }
    var cursor = Syntax { .. };
    var stack: Call[>..] = [];
    while cursor.pos < src.len {
        let start = cursor.pos;
        let ch = src[start];
        if ch == '"' {
            if !quoted_token(src,cursor,ch) { return CALC_INVALID; }
        } else if ch == '#' {
            if !error_token(src,cursor) { return CALC_INVALID; }
        } else if ch == '{' {
            var constants = ConstantArray { .. };
            if !constant_array(src,cursor,constants) { return CALC_INVALID; }
            if constants.items.len > MAX_SPILL_CELLS { return SPILL_LIMIT; }
        } else if ch == '(' {
            cursor.pos++;
            stack.push(Call { .. });
        } else if ch == ')' {
            cursor.pos++;
            if stack.len == 0 { return CALC_INVALID; }
            let call = stack[stack.len-1];
            if call.count > 32 || (call.array && cursor.pos != src.len) { return CALC_INVALID; }
            stack.pop();
        } else if ch == ',' {
            if stack.len == 0 || !stack[stack.len-1].function { return CALC_INVALID; }
            stack[stack.len-1].count++;
            cursor.pos++;
        } else if ascii::is_digit(ch) || ch == '.' {
            var operand = Operand { .. };
            if !numeric_atom(src,cursor,operand) { return CALC_INVALID; }
        } else if name_start(ch) || ch == '$' || ch == '\'' {
            if ch == '\'' {
                if !quoted_token(src,cursor,ch) { return CALC_INVALID; }
            } else { identifier(src,cursor); }
            if cursor.pos < src.len && src[cursor.pos] == '(' {
                let name = upper_ascii(src[start..cursor.pos]);
                let array = name[..] == "SEQUENCE" || name[..] == "TRANSPOSE";
                if array && start != 0 { return CALC_INVALID; }
                cursor.pos++;
                spaces(src,cursor);
                let n = if cursor.pos < src.len && src[cursor.pos] == ')' { 0 } else { 1 };
                let conditional = name[..] == "SUMIF" || name[..] == "COUNTIF" || name[..] == "AVERAGEIF";
                stack.push(Call { function: true, count: n, array: array, transpose: name[..] == "TRANSPOSE",
                                  aggregate: scalar_aggregate(name[..]), conditional: conditional, .. });
                continue;
            }
            if cursor.pos < src.len && src[cursor.pos] == '!' { cursor.pos++; identifier(src,cursor); }
            let range = cursor.pos < src.len && src[cursor.pos] == ':';
            if range { cursor.pos++; identifier(src,cursor); }
            let area = src[start..cursor.pos];
            let sheet,r0,bottom,c0,right,ok = parse_range_bounds(wb,area,c.sheet);
            if !ok {
                if range { return CALC_INVALID; }
                continue;
            }
            var r1 = bottom;
            var c1 = right;
            let top = stack.len-1;
            let conditional = top >= 0 && stack[top].conditional;
            if conditional {
                // The third argument supplies a start cell. Its effective extent
                // comes from the first argument, including pending formula cells.
                if stack[top].count == 1 {
                    stack[top].criteria = Shape { rows: r1-r0+1, cols: c1-c0+1 };
                } else if stack[top].count == 3 && stack[top].criteria.rows > 0 {
                    r1 = r0+stack[top].criteria.rows-1;
                    c1 = c0+stack[top].criteria.cols-1;
                }
                if r1 >= MAX_ROWS || c1 >= MAX_COLS || (r1-r0+1)*(c1-c0+1) > MAX_CELLS { continue; }
            }
            let size = (r1-r0+1)*(c1-c0+1);
            let transpose = stack.len != 0 && stack[stack.len-1].transpose;
            if size > 256 && !transpose {
                if !conditional && (stack.len == 0 || !stack[stack.len-1].aggregate) { return CALC_LIMIT; }
                plan.visits += wb.cells.len;
                if !policy::dag_edge_budget_ok(plan.visits) { return CALC_LIMIT; }
                for source,p in wb.cells {
                    if source.sheet == sheet && source.has_formula && !source.preserve_cache && source.row >= r0 && source.row <= r1 &&
                       source.col >= c0 && source.col <= c1 { add_dependency(plan,p,idx); }
                }
                continue;
            }
            if transpose && size > MAX_SPILL_CELLS { return SPILL_LIMIT; }
            plan.visits += size;
            if !policy::dag_edge_budget_ok(plan.visits) { return CALC_LIMIT; }
            for row in r1-r0+1 {
                for col in c1-c0+1 {
                    let p = find_cell(wb,sheet,r0+row,c0+col);
                    if p >= 0 && wb.cells[p].has_formula && !wb.cells[p].preserve_cache {
                        add_dependency(plan,p,idx);
                    }
                }
            }
        } else {
            if ch == '@' || ch == ':' { return CALC_INVALID; }
            cursor.pos++;
        }
    }
    return "";
}

// The desktop binds names and table references into temporary ranges.
// Schedule dependencies first so reductions can read every source cache.
// Only the explicitly bound expressions opt into native array arithmetic.
fn calculate(wb: Workbook&, plan: Calculation&, bound_start: i64 = -1) -> const u8[:] {
    wb.native_calculation = true;
    defer wb.native_calculation = false;
    plan.shapes.resize(wb.cells.len,Shape { .. });
    plan.first.resize(wb.cells.len,-1);
    plan.degree.resize(wb.cells.len,0);
    var count = 0;
    for i in wb.cells.len {
        if !wb.cells[i].has_formula || wb.cells[i].preserve_cache { continue; }
        let issue = collect_references(wb,i,plan);
        if issue.len > 0 { return issue; }
        if plan.degree[i] == 0 { enqueue(plan.ready,i); }
        wb.cells[i].state = 3;
        count++;
    }
    wb.function_issue = 0;
    wb.expanded_cells = 0;
    wb.recalc_count = 0;
    while plan.ready.len > 0 {
        let idx = dequeue(plan.ready);
        let automatic = bound_start >= 0;
        wb.native_calculation = !automatic || wb.cells[idx].formula_off >= bound_start;
        var value = eval_cell_index(wb,idx,0);
        if automatic && wb.function_issue == 1 {
            // The desktop has additional scalar functions. Retry only this
            // cell so unrelated reductions retain their array arithmetic.
            wb.function_issue = 0;
            wb.native_calculation = false;
            wb.cells[idx].state = 3;
            wb.recalc_count--;
            value = eval_cell_index(wb,idx,0);
        }
        if wb.function_issue == 10 { return SPILL_LIMIT; }
        if wb.function_issue == 11 { return CALC_LIMIT; }
        if wb.function_issue == 1 { return UNSUPPORTED_FUNCTION; }
        if wb.function_issue == 2 { return "use.office.spreadsheet_formula_function_arity"; }
        if wb.function_issue == 3 { return ARRAY_INVALID; }
        if wb.function_issue == 4 { return "use.office.spreadsheet_formula_sumif_criteria_unsupported"; }
        if wb.function_issue == 5 { return "use.office.spreadsheet_formula_countif_criteria_unsupported"; }
        if wb.function_issue == 6 { return "use.office.spreadsheet_formula_averageif_criteria_unsupported"; }
        if wb.function_issue == 7 { return "use.office.spreadsheet_formula_sumif_range_unsupported"; }
        if wb.function_issue == 8 { return "use.office.spreadsheet_formula_countif_range_unsupported"; }
        if wb.function_issue == 9 { return "use.office.spreadsheet_formula_averageif_range_unsupported"; }
        plan.shapes[idx] = wb.last_shape;
        if value.invalid_text || wb.invalid_text || wb.recalc_count != plan.order.len+1 { return CALC_INVALID; }
        if !automatic {
            let issue = array_result(wb,idx,plan.shapes[idx],plan.spill);
            if issue.len > 0 { return issue; }
        }
        plan.order.push(idx);
        var e = plan.first[idx];
        while e >= 0 {
            let target = plan.links[e].dependent;
            plan.degree[target]--;
            if plan.degree[target] == 0 { enqueue(plan.ready,target); }
            e = plan.links[e].next;
        }
    }
    if plan.order.len != count { return "use.office.spreadsheet_formula_cycle"; }
    return "";
}

// OOXML native caches and calculation receipts use the same shortest
// round-tripping digits, in decimal notation even for tiny magnitudes.
fn native_number(value: f64, out: u8[>..]&) {
    if value == 0.0 { out.push('0'); return; }
    var mantissa: u8[17] = [0;17];
    var point = 0;
    let n = float_text::shortest_digits(abs(value),mantissa[..],point);
    if value < 0.0 { out.push('-'); }
    if point <= 0 {
        out.append("0.");
        for i in -point { out.push('0'); }
        out.append(mantissa[..n]);
    } else if point >= n {
        out.append(mantissa[..n]);
        for i in point-n { out.push('0'); }
    } else {
        out.append(mantissa[..point]);
        out.push('.');
        out.append(mantissa[point..n]);
    }
}
