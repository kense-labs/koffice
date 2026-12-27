import std;
import koffice_formula;

fn test_formula_len_counts_utf16_code_units() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb,"Text");
    assert(formula::set_cell_value(wb,s,0,0,formula::val_text("合同")));
    assert(formula::set_cell_formula(wb,s,0,1,"=LEN(A1)"));
    assert(formula::set_cell_formula(wb,s,1,1,"=LEN(\"合同\")"));
    assert(formula::set_cell_formula(wb,s,2,1,"=LEN(\"A中😀\")"));
    assert(formula::set_cell_formula(wb,s,3,1,"=LEN(\"\")"));
    assert(formula::set_cell_formula(wb,s,4,1,"=LEN(\" a \")"));
    assert(formula::recalculate_all(wb) == 5);
    let expected: i64[5] = [2,2,4,0,3];
    for n, row in expected {
        let result = formula::eval_coord(wb,s,row,1,0);
        assert(result.kind == formula::VAL_NUMBER && result.num == n);
    }
}

fn test_formula_arithmetic_functions_and_structured_refs() {
    var wb = formula::Workbook { .. };
    let s0 = formula::add_sheet(wb, "Sales");
    let s1 = formula::add_sheet(wb, "Summary");
    assert(s0 == 0 && s1 == 1);

    // Header row 0: Item | Qty | Price
    assert(formula::set_cell_value(wb, s0, 0, 0, formula::val_text("Item")));
    assert(formula::set_cell_value(wb, s0, 0, 1, formula::val_text("Qty")));
    assert(formula::set_cell_value(wb, s0, 0, 2, formula::val_text("Price")));
    // Data rows 1..2
    assert(formula::set_cell_value(wb, s0, 1, 1, formula::val_num(4.0)));
    assert(formula::set_cell_value(wb, s0, 1, 2, formula::val_num(25.0)));
    assert(formula::set_cell_value(wb, s0, 2, 1, formula::val_num(6.0)));
    assert(formula::set_cell_value(wb, s0, 2, 2, formula::val_num(15.0)));
    assert(formula::register_table(wb, s0, "SalesTbl", 0, 2, 0, 2, true, false, "Item\nQty\nPrice"));

    // Formulas: SUM, AVERAGE, IF, cross-sheet ref, structured table ref, percentage
    assert(formula::set_cell_formula(wb, s0, 3, 1, "=SUM(B2:B3)"));
    assert(formula::set_cell_formula(wb, s0, 3, 2, "=AVERAGE(C2:C3)"));
    assert(formula::set_cell_formula(wb, s1, 0, 0, "=SUM(SalesTbl[[#Data],[Qty]]) * 10% + Sales!C4"));
    assert(formula::set_cell_formula(wb, s1, 0, 1, "=IF(A1>20, \"High\", \"Low\")"));
    assert(formula::set_cell_formula(wb, s1, 0, 2, "=IFERROR(1/0, 99)"));

    let recalced = formula::recalculate_all(wb);
    assert(recalced == 5);

    let v_sum = formula::eval_coord(wb, s0, 3, 1, 0);
    assert(v_sum.kind == formula::VAL_NUMBER && v_sum.num == 10.0);
    let v_avg = formula::eval_coord(wb, s0, 3, 2, 0);
    assert(v_avg.kind == formula::VAL_NUMBER && v_avg.num == 20.0);
    let v_cross = formula::eval_coord(wb, s1, 0, 0, 0);
    assert(v_cross.kind == formula::VAL_NUMBER && v_cross.num == 21.0);
    let v_if = formula::eval_coord(wb, s1, 0, 1, 0);
    assert(v_if.kind == formula::VAL_TEXT && v_if.text[..] == "High");
    let v_iferr = formula::eval_coord(wb, s1, 0, 2, 0);
    assert(v_iferr.kind == formula::VAL_NUMBER && v_iferr.num == 99.0);
}

fn test_formula_cycle_detection_settles_explicitly() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Cycle");
    assert(formula::set_cell_formula(wb, s, 0, 0, "=B1+1"));
    assert(formula::set_cell_formula(wb, s, 0, 1, "=A1+1"));
    formula::recalculate_all(wb);
    let va = formula::eval_coord(wb, s, 0, 0, 0);
    assert(va.kind == formula::VAL_ERROR && va.text[..] == "#CIRC!");
}
