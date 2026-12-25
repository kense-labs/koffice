import std;
import koffice_formula;

fn test_formula_math_sqrt_power_mod_pi() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "M");
    formula::set_cell_formula(wb, s, 0, 0, "=SQRT(144)+POWER(3,4)+MOD(29,6)");
    formula::set_cell_formula(wb, s, 1, 0, "=ROUND(PI(), 2)");
    formula::set_cell_formula(wb, s, 2, 0, "=ABS(-42)+ROUND(3.6, 0)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 98.0);
    let p = formula::eval_coord(wb, s, 1, 0, 0).num;
    assert(p > 3.139 && p < 3.141);
    assert(formula::eval_coord(wb, s, 2, 0, 0).num == 46.0);
}

fn test_formula_text_concat_left_right_mid_len() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "T");
    formula::set_cell_formula(wb, s, 0, 0, "=CONCATENATE(\"K\", \"Office\", \"2026\")");
    formula::set_cell_formula(wb, s, 1, 0, "=LEFT(A1, 7)");
    formula::set_cell_formula(wb, s, 2, 0, "=RIGHT(A1, 4)");
    formula::set_cell_formula(wb, s, 3, 0, "=MID(A1, 2, 6)");
    formula::set_cell_formula(wb, s, 4, 0, "=LEN(A1)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).text[..] == "KOffice2026");
    assert(formula::eval_coord(wb, s, 1, 0, 0).text[..] == "KOffice");
    assert(formula::eval_coord(wb, s, 2, 0, 0).text[..] == "2026");
    assert(formula::eval_coord(wb, s, 3, 0, 0).text[..] == "Office");
    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 11.0);
}

fn test_formula_text_case_and_trim() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "C");
    formula::set_cell_formula(wb, s, 0, 0, "=UPPER(TRIM(\"  koffice  \"))");
    formula::set_cell_formula(wb, s, 1, 0, "=LOWER(\"HELLO\")");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).text[..] == "KOFFICE");
    assert(formula::eval_coord(wb, s, 1, 0, 0).text[..] == "hello");
}

fn test_formula_logic_if_and_or_not_na() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "L");
    formula::set_cell_formula(wb, s, 0, 0, "=IF(AND(TRUE, NOT(FALSE)), 100, 0)");
    formula::set_cell_formula(wb, s, 1, 0, "=IF(OR(FALSE, 5>3), \"yes\", \"no\")");
    formula::set_cell_formula(wb, s, 2, 0, "=IFERROR(NA(), \"recovered\")");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 100.0);
    assert(formula::eval_coord(wb, s, 1, 0, 0).text[..] == "yes");
    assert(formula::eval_coord(wb, s, 2, 0, 0).text[..] == "recovered");
}

fn test_formula_sumif_countif_averageif_wildcards() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "W");
    formula::set_cell_value(wb, s, 0, 0, formula::val_text("apple"));
    formula::set_cell_value(wb, s, 1, 0, formula::val_text("apricot"));
    formula::set_cell_value(wb, s, 2, 0, formula::val_text("banana"));
    formula::set_cell_value(wb, s, 0, 1, formula::val_num(10.0));
    formula::set_cell_value(wb, s, 1, 1, formula::val_num(30.0));
    formula::set_cell_value(wb, s, 2, 1, formula::val_num(50.0));
    formula::set_cell_formula(wb, s, 3, 0, "=COUNTIF(A1:A3, \"ap*\")");
    formula::set_cell_formula(wb, s, 3, 1, "=SUMIF(A1:A3, \"ap*\", B1:B3)");
    formula::set_cell_formula(wb, s, 4, 1, "=AVERAGEIF(B1:B3, \">=20\")");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 3, 0, 0).num == 2.0);
    assert(formula::eval_coord(wb, s, 3, 1, 0).num == 40.0);
    assert(formula::eval_coord(wb, s, 4, 1, 0).num == 40.0);
}

fn test_formula_subtotal_codes_1_to_11_and_101_to_111() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Sub");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(4.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(8.0));
    formula::set_cell_value(wb, s, 2, 0, formula::val_num(12.0));
    formula::set_cell_formula(wb, s, 3, 0, "=SUBTOTAL(1, A1:A3)");
    formula::set_cell_formula(wb, s, 4, 0, "=SUBTOTAL(4, A1:A3)");
    formula::set_cell_formula(wb, s, 5, 0, "=SUBTOTAL(5, A1:A3)");
    formula::set_cell_formula(wb, s, 6, 0, "=SUBTOTAL(109, A1:A3)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 3, 0, 0).num == 8.0);
    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 12.0);
    assert(formula::eval_coord(wb, s, 5, 0, 0).num == 4.0);
    assert(formula::eval_coord(wb, s, 6, 0, 0).num == 24.0);
}

fn test_formula_unknown_func_name_error_and_iferror_recovery() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Lk");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(111.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(222.0));
    formula::set_cell_formula(wb, s, 2, 0, "=UNKNOWN_FN(A1:A2)");
    formula::set_cell_formula(wb, s, 2, 1, "=IFERROR(UNKNOWN_FN(A1), A2)");
    formula::set_cell_formula(wb, s, 3, 1, "=SUM(A1:A2)");
    let _ = formula::recalculate_all(wb);
    let err_v = formula::eval_coord(wb, s, 2, 0, 0);
    assert(err_v.kind == formula::VAL_ERROR);
    assert(formula::eval_coord(wb, s, 2, 1, 0).num == 222.0);
    assert(formula::eval_coord(wb, s, 3, 1, 0).num == 333.0);
}

fn test_formula_row_column_coords() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "RC");
    formula::set_cell_formula(wb, s, 4, 2, "=ROW()+COLUMN()");
    formula::set_cell_formula(wb, s, 0, 0, "=ROW(D10)+COLUMN(D10)");
    let _ = formula::recalculate_all(wb);
    // (row 4 -> 5, col 2 -> 3) => 8; D10 => 10 + 4 = 14
    assert(formula::eval_coord(wb, s, 4, 2, 0).num == 8.0);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 14.0);
}

fn test_formula_sequence_and_transpose_spill_clearance() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Dyn");
    formula::set_cell_formula(wb, s, 0, 0, "=SEQUENCE(2,2,1,1)");
    let _ = formula::recalculate_with_spill(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 1.0);
    assert(formula::eval_coord(wb, s, 0, 1, 0).num == 2.0);
    assert(formula::eval_coord(wb, s, 1, 0, 0).num == 3.0);
    assert(formula::eval_coord(wb, s, 1, 1, 0).num == 4.0);

    formula::set_cell_formula(wb, s, 3, 0, "=TRANSPOSE(A1:B2)");
    let _ = formula::recalculate_with_spill(wb);
    assert(formula::eval_coord(wb, s, 3, 1, 0).num == 3.0);
    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 2.0);
}

fn test_formula_named_range_evaluation() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "NR");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(100.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(250.0));
    assert(formula::add_named_range(wb, "Q1_TOTAL", "SUM(A1:A2)"));
    formula::set_cell_formula(wb, s, 2, 0, "=Q1_TOTAL*2");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 2, 0, 0).num == 700.0);
}

fn test_formula_cross_sheet_chain() {
    var wb = formula::Workbook { .. };
    let s0 = formula::add_sheet(wb, "Data");
    let s1 = formula::add_sheet(wb, "Report");
    formula::set_cell_value(wb, s0, 0, 0, formula::val_num(50.0));
    formula::set_cell_formula(wb, s1, 0, 0, "=Data!A1+25");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s1, 0, 0, 0).num == 75.0);
}

fn test_formula_operator_precedence_and_unary_minus() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Op");
    formula::set_cell_formula(wb, s, 0, 0, "=2+3*4-5");
    formula::set_cell_formula(wb, s, 1, 0, "=(2+3)*(4-1)");
    formula::set_cell_formula(wb, s, 2, 0, "=-10+25");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 9.0);
    assert(formula::eval_coord(wb, s, 1, 0, 0).num == 15.0);
    assert(formula::eval_coord(wb, s, 2, 0, 0).num == 15.0);
}

fn test_formula_min_max_count_counta_aggregates() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Agg");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(7.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(2.0));
    formula::set_cell_value(wb, s, 2, 0, formula::val_text("label"));
    formula::set_cell_value(wb, s, 3, 0, formula::val_num(19.0));
    formula::set_cell_formula(wb, s, 4, 0, "=MIN(A1:A4)");
    formula::set_cell_formula(wb, s, 5, 0, "=MAX(A1:A4)");
    formula::set_cell_formula(wb, s, 6, 0, "=COUNT(A1:A4)");
    formula::set_cell_formula(wb, s, 7, 0, "=COUNTA(A1:A4)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 2.0);
    assert(formula::eval_coord(wb, s, 5, 0, 0).num == 19.0);
    assert(formula::eval_coord(wb, s, 6, 0, 0).num == 3.0);
    assert(formula::eval_coord(wb, s, 7, 0, 0).num == 4.0);
}

fn test_formula_string_concat_operator_and_comparisons() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Str");
    formula::set_cell_formula(wb, s, 0, 0, "=\"A\"&\"-\"&\"B\"");
    formula::set_cell_formula(wb, s, 1, 0, "=IF(10<>20, 1, 0)");
    formula::set_cell_formula(wb, s, 2, 0, "=IF(5<=5, 1, 0)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).text[..] == "A-B");
    assert(formula::eval_coord(wb, s, 1, 0, 0).num == 1.0);
    assert(formula::eval_coord(wb, s, 2, 0, 0).num == 1.0);
}

fn test_formula_cycle_recovery_after_edit() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Cyc");
    formula::set_cell_formula(wb, s, 0, 0, "=B1+1");
    formula::set_cell_formula(wb, s, 0, 1, "=A1+1");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).kind == formula::VAL_ERROR);
    // Break cycle -> recalculation settles cleanly
    formula::set_cell_value(wb, s, 0, 1, formula::val_num(9.0));
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 10.0);
}

fn test_formula_blank_cell_coercion_in_arithmetic() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Blk");
    formula::set_cell_formula(wb, s, 0, 0, "=Z99+5");
    formula::set_cell_formula(wb, s, 1, 0, "=SUM(Z1:Z10)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 0, 0, 0).num == 5.0);
    assert(formula::eval_coord(wb, s, 1, 0, 0).num == 0.0);
}
