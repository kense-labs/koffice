// Explicit Dependency DAG & Incremental Dirty-Propagation Engine for koffice_formula.
// Re-evaluates ONLY downstream formula cells reachable from an edited precedent cell.
namespace formula;
import std;
import koffice_policy;
import .eval;

struct DagEdge {
    precedent_idx: i64 = 0, // cell being referenced
    dependent_idx: i64 = 0, // formula cell referencing precedent
}

root struct DependencyGraph {
    edges: DagEdge[>..] = [],
}

// Scan formula text for A1 cell/range references and add directed edges precedent -> dependent.
fn rebuild_dag(wb: const Workbook&, dag: DependencyGraph&) -> bool {
    dag.edges.clear();
    for ci in wb.cells.len {
        let c = wb.cells[ci];
        if !c.has_formula { continue; }
        let expr = wb.formulas[c.formula_off..c.formula_off + c.formula_len];
        var i = 0;
        var in_q = false;
        while i < expr.len {
            if expr[i] == '"' { in_q = !in_q; i++; continue; }
            if in_q { i++; continue; }
            if (expr[i] >= 'A' && expr[i] <= 'Z') || (expr[i] >= 'a' && expr[i] <= 'z') || expr[i] == '$' {
                let s0 = i;
                while i < expr.len && (ascii::is_alnum(expr[i]) || expr[i] == '$' || expr[i] == ':' || expr[i] == '!') { i++; }
                let tok = expr[s0..i];
                // Skip function calls (followed by '(')
                if i < expr.len && expr[i] == '(' { continue; }
                var tsheet = c.sheet;
                var body = tok;
                let bang = find(tok, "!");
                if bang > 0 {
                    let sh = find_sheet(wb, tok[..bang]);
                    if sh >= 0 { tsheet = sh; }
                    body = tok[bang + 1..];
                }
                let colon = find(body, ":");
                if colon > 0 {
                    let r0, c0, ok0 = parse_a1(body[..colon]);
                    let r1, c1, ok1 = parse_a1(body[colon + 1..]);
                    if ok0 && ok1 {
                        let ra = min(r0, r1); let rb = max(r0, r1);
                        let ca = min(c0, c1); let cb = max(c0, c1);
                        if (rb - ra + 1) * (cb - ca + 1) <= 256 {
                            var r = ra;
                            while r <= rb {
                                var col = ca;
                                while col <= cb {
                                    let pi = find_cell(wb, tsheet, r, col);
                                    if pi >= 0 && policy::dag_edge_budget_ok(dag.edges.len + 1) {
                                        dag.edges.push(DagEdge { precedent_idx: pi, dependent_idx: ci });
                                    }
                                    col++;
                                }
                                r++;
                            }
                        }
                    }
                } else {
                    let r0, c0, ok0 = parse_a1(body);
                    if ok0 {
                        let pi = find_cell(wb, tsheet, r0, c0);
                        if pi >= 0 && policy::dag_edge_budget_ok(dag.edges.len + 1) {
                            dag.edges.push(DagEdge { precedent_idx: pi, dependent_idx: ci });
                        }
                    }
                }
            } else {
                i++;
            }
        }
    }
    return true;
}

// Incrementally mark & re-evaluate ONLY formula cells reachable from (sheet, row, col).
// Returns number of formula cells actually evaluated (strictly <= total formulas).
fn recalculate_incremental(wb: Workbook&, dag: const DependencyGraph&, sheet: i64, row: i64, col: i64) -> i64 {
    let root_idx = find_cell(wb, sheet, row, col);
    if root_idx < 0 { return 0; }
    var dirty_flags: bool[>..] = [];
    dirty_flags.resize(wb.cells.len, false);

    // BFS over DAG edges starting at root_idx
    var queue: i64[>..] = [root_idx];
    var head = 0;
    if wb.cells[root_idx].has_formula { dirty_flags[root_idx] = true; }
    while head < queue.len {
        let cur = queue[head];
        head++;
        for e in dag.edges {
            if e.precedent_idx == cur && e.dependent_idx >= 0 && e.dependent_idx < wb.cells.len {
                if !dirty_flags[e.dependent_idx] {
                    dirty_flags[e.dependent_idx] = true;
                    queue.push(e.dependent_idx);
                }
            }
        }
    }

    // Mark only affected cells as state=3 (dirty)
    for i in wb.cells.len {
        if dirty_flags[i] && wb.cells[i].has_formula {
            var c = wb.cells[i];
            c.state = 3;
            wb.cells[i] = c;
        }
    }

    wb.recalc_count = 0;
    for i in wb.cells.len {
        if dirty_flags[i] && wb.cells[i].has_formula && wb.cells[i].state != 2 {
            eval_cell_index(wb, i, 0);
        }
    }
    return wb.recalc_count;
}
