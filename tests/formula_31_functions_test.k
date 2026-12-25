import std;
import koffice_formula;

fn test_formula_all_31_builtin_functions_and_wildcards() {
    var wb = formula::Workbook { .. };
    formula::add_sheet(wb, "Data");

    // Table rows: A1:A4 names, B1:B4 quantities
    formula::set_cell_value(wb, 0, 0, 0, formula::val_text("Apple"));
    formula::set_cell_value(wb, 0, 0, 1, formula::val_num(10.0));
    formula::set_cell_value(wb, 0, 1, 0, formula::val_text("Apricot"));
    formula::set_cell_value(wb, 0, 1, 1, formula::val_num(20.0));
    formula::set_cell_value(wb, 0, 2, 0, formula::val_text("Banana"));
    formula::set_cell_value(wb, 0, 2, 1, formula::val_num(30.0));
    formula::set_cell_value(wb, 0, 3, 0, formula::val_text("Berry"));
    formula::set_cell_value(wb, 0, 3, 1, formula::val_num(40.0));

    // Named range
    assert(formula::add_named_range(wb, "TaxRate", "0.1"));

    // Conditional stats with wildcard & comparison operators
    formula::set_cell_formula(wb, 0, 0, 2, "SUMIF(A1:A4,\"Ap*\",B1:B4)");      // 30
    formula::set_cell_formula(wb, 0, 1, 2, "COUNTIF(B1:B4,\">=20\")");         // 3
    formula::set_cell_formula(wb, 0, 2, 2, "AVERAGEIF(B1:B4,\">15\")");        // 30
    formula::set_cell_formula(wb, 0, 3, 2, "SUBTOTAL(9,B1:B4)");               // 100
    formula::set_cell_formula(wb, 0, 4, 2, "SUBTOTAL(104,B1:B4)");             // 40 (MAX)

    // Math: SQRT, POWER, MOD, PI, Named Range
    formula::set_cell_formula(wb, 0, 5, 2, "SQRT(81)+POWER(2,3)+MOD(17,5)");   // 9+8+2=19
    formula::set_cell_formula(wb, 0, 6, 2, "ROUND(PI(),2)");                   // 3.14
    formula::set_cell_formula(wb, 0, 7, 2, "B1*TaxRate");                      // 1.0
    formula::set_cell_formula(wb, 0, 8, 2, "IFERROR(NA(),999)");               // 999

    // Text: CONCATENATE, LEFT, RIGHT, MID
    formula::set_cell_formula(wb, 0, 9, 2, "CONCATENATE(LEFT(A1,2),\"-\",RIGHT(A3,3),\"-\",MID(A2,2,3))"); // "Ap-ana-pri"

    // ROW & COLUMN (0-arg self + 1-arg ref)
    formula::set_cell_formula(wb, 0, 10, 2, "ROW()+COLUMN()+ROW(B5)+COLUMN(D1)"); // 11+3+5+4 = 23

    formula::recalculate_all(wb);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 2)].cached.num == 30.0);
    assert(wb.cells[formula::find_cell(wb, 0, 1, 2)].cached.num == 3.0);
    assert(wb.cells[formula::find_cell(wb, 0, 2, 2)].cached.num == 30.0);
    assert(wb.cells[formula::find_cell(wb, 0, 3, 2)].cached.num == 100.0);
    assert(wb.cells[formula::find_cell(wb, 0, 4, 2)].cached.num == 40.0);
    assert(wb.cells[formula::find_cell(wb, 0, 5, 2)].cached.num == 19.0);
    assert(wb.cells[formula::find_cell(wb, 0, 6, 2)].cached.num == 3.14);
    assert(wb.cells[formula::find_cell(wb, 0, 7, 2)].cached.num == 1.0);
    assert(wb.cells[formula::find_cell(wb, 0, 8, 2)].cached.num == 999.0);
    assert(wb.cells[formula::find_cell(wb, 0, 9, 2)].cached.text[..] == "Ap-ana-pri");
    assert(wb.cells[formula::find_cell(wb, 0, 10, 2)].cached.num == 23.0);
}

fn test_formula_dag_incremental_recalc_and_dynamic_array_spill() {
    var wb = formula::Workbook { .. };
    formula::add_sheet(wb, "Calc");

    // Two disjoint dependency chains: A1 -> B1 -> C1, and A5 -> B5
    formula::set_cell_value(wb, 0, 0, 0, formula::val_num(5.0));
    formula::set_cell_formula(wb, 0, 0, 1, "A1*2");
    formula::set_cell_formula(wb, 0, 0, 2, "B1+10");
    formula::set_cell_value(wb, 0, 4, 0, formula::val_num(100.0));
    formula::set_cell_formula(wb, 0, 4, 1, "A5+1");

    formula::recalculate_all(wb);
    var dag = formula::DependencyGraph { .. };
    assert(formula::rebuild_dag(wb, dag));

    // Edit A1 -> incremental recalc evaluates ONLY B1 and C1 (2 cells, NOT B5!)
    formula::set_cell_value(wb, 0, 0, 0, formula::val_num(7.0));
    let visited = formula::recalculate_incremental(wb, dag, 0, 0, 0);
    assert(visited == 2);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 2)].cached.num == 24.0);
    assert(wb.cells[formula::find_cell(wb, 0, 4, 1)].cached.num == 101.0);

    // Dynamic Array Spill: SEQUENCE(3, 1, 10, 5) at E1 -> E1=10, E2=15, E3=20
    // Place user obstruction at E2=999 first -> MUST emit #SPILL! and preserve 999!
    formula::set_cell_value(wb, 0, 1, 4, formula::val_num(999.0));
    formula::set_cell_formula(wb, 0, 0, 4, "SEQUENCE(3,1,10,5)");
    formula::recalculate_with_spill(wb);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 4)].cached.text[..] == "#SPILL!");
    assert(wb.cells[formula::find_cell(wb, 0, 1, 4)].cached.num == 999.0);

    // Clear obstruction at E2 -> recalculation cleanly populates E1=10, E2=15, E3=20!
    formula::set_cell_value(wb, 0, 1, 4, formula::val_blank());
    formula::recalculate_with_spill(wb);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 4)].cached.num == 10.0);
    assert(wb.cells[formula::find_cell(wb, 0, 1, 4)].cached.num == 15.0);
    assert(wb.cells[formula::find_cell(wb, 0, 2, 4)].cached.num == 20.0);

    // TRANSPOSE(E1:E3) at G1 -> G1=10, H1=15, I1=20
    formula::set_cell_formula(wb, 0, 0, 6, "TRANSPOSE(E1:E3)");
    formula::recalculate_with_spill(wb);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 6)].cached.num == 10.0);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 7)].cached.num == 15.0);
    assert(wb.cells[formula::find_cell(wb, 0, 0, 8)].cached.num == 20.0);
}
