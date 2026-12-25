import std;
import koffice_formula;

fn ga_near(a: f64, b: f64, eps: f64) -> bool { return abs(a - b) <= eps; }

fn eval_one(expr: const u8[:]) -> formula::Value {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "S");
    assert(formula::set_cell_formula(wb, s, 0, 0, expr));
    let _ = formula::recalculate_all(wb);
    return formula::eval_coord(wb, s, 0, 0, 0);
}

fn test_ga_formula_strict_f64_leading_zeros_and_scientific() {
    let a, ok1 = formula::parse_f64_strict("0.05");
    let b, ok2 = formula::parse_f64_strict("0.00025");
    let c, ok3 = formula::parse_f64_strict("-1.5e-3");
    let d, ok4 = formula::parse_f64_strict("2.5E+2");
    assert(ok1 && ga_near(a, 0.05, 1e-9));
    assert(ok2 && ga_near(b, 0.00025, 1e-9));
    assert(ok3 && ga_near(c, -0.0015, 1e-9));
    assert(ok4 && ga_near(d, 250.0, 1e-9));
    let _, bad = formula::parse_f64_strict("abc");
    assert(!bad);
}

fn test_ga_formula_vlookup_approx_and_exact_na() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "V");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(0.0)); formula::set_cell_value(wb, s, 0, 1, formula::val_text("F"));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(60.0)); formula::set_cell_value(wb, s, 1, 1, formula::val_text("D"));
    formula::set_cell_value(wb, s, 2, 0, formula::val_num(80.0)); formula::set_cell_value(wb, s, 2, 1, formula::val_text("B"));
    formula::set_cell_value(wb, s, 3, 0, formula::val_num(90.0)); formula::set_cell_value(wb, s, 3, 1, formula::val_text("A"));
    formula::set_cell_formula(wb, s, 5, 0, "=VLOOKUP(85, A1:B4, 2, TRUE)");
    formula::set_cell_formula(wb, s, 5, 1, "=VLOOKUP(85, A1:B4, 2, FALSE)");
    formula::set_cell_formula(wb, s, 5, 2, "=VLOOKUP(90, A1:B4, 5, FALSE)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 5, 0, 0).text[..] == "B");
    assert(formula::eval_coord(wb, s, 5, 1, 0).text[..] == "#N/A");
    assert(formula::eval_coord(wb, s, 5, 2, 0).text[..] == "#REF!");
}

fn test_ga_formula_hlookup_and_xlookup_horizontal() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "H");
    formula::set_cell_value(wb, s, 0, 0, formula::val_text("Q1")); formula::set_cell_value(wb, s, 0, 1, formula::val_text("Q2")); formula::set_cell_value(wb, s, 0, 2, formula::val_text("Q3"));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(10.0)); formula::set_cell_value(wb, s, 1, 1, formula::val_num(25.0)); formula::set_cell_value(wb, s, 1, 2, formula::val_num(40.0));
    formula::set_cell_formula(wb, s, 3, 0, "=HLOOKUP(\"Q2\", A1:C2, 2, FALSE)");
    formula::set_cell_formula(wb, s, 3, 1, "=XLOOKUP(\"Q3\", A1:C1, A2:C2, 0)");
    formula::set_cell_formula(wb, s, 3, 2, "=INDEX(A2:C2, 2)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 3, 0, 0).num == 25.0);
    assert(formula::eval_coord(wb, s, 3, 1, 0).num == 40.0);
    assert(formula::eval_coord(wb, s, 3, 2, 0).num == 25.0);
}

fn test_ga_formula_match_modes_and_2d_index() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "M");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(10.0)); formula::set_cell_value(wb, s, 0, 1, formula::val_num(100.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(20.0)); formula::set_cell_value(wb, s, 1, 1, formula::val_num(200.0));
    formula::set_cell_value(wb, s, 2, 0, formula::val_num(30.0)); formula::set_cell_value(wb, s, 2, 1, formula::val_num(300.0));
    formula::set_cell_formula(wb, s, 4, 0, "=MATCH(25, A1:A3, 1)");
    formula::set_cell_formula(wb, s, 4, 1, "=INDEX(A1:B3, 3, 2)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 2.0);
    assert(formula::eval_coord(wb, s, 4, 1, 0).num == 300.0);
}

fn test_ga_formula_sumproduct_mismatch_error() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "SP");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(2.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_num(3.0));
    formula::set_cell_formula(wb, s, 3, 0, "=SUMPRODUCT(A1:A2, B1:B3)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 3, 0, 0).kind == formula::VAL_ERROR);
}

fn test_ga_formula_stats_var_stdev_geomean_harmean_mode() {
    assert(ga_near(eval_one("=VAR(2, 4, 4, 4, 5, 5, 7, 9)").num, 4.5714, 0.01));
    assert(ga_near(eval_one("=VARP(2, 4, 4, 4, 5, 5, 7, 9)").num, 4.0, 0.001));
    assert(ga_near(eval_one("=STDEV(2, 4, 4, 4, 5, 5, 7, 9)").num, 2.138, 0.01));
    assert(ga_near(eval_one("=GEOMEAN(4, 9)").num, 6.0, 0.001));
    assert(ga_near(eval_one("=HARMEAN(2, 6)").num, 3.0, 0.001));
    assert(eval_one("=MODE(1, 2, 2, 3, 4)").num == 2.0);
    assert(eval_one("=PRODUCT(2, 3, 4)").num == 24.0);
}

fn test_ga_formula_stats_quartile_countblank() {
    assert(eval_one("=QUARTILE(10, 20, 30, 40, 2)").num == 25.0);
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "CB");
    formula::set_cell_value(wb, s, 0, 0, formula::val_num(1.0));
    formula::set_cell_value(wb, s, 2, 0, formula::val_text("ok"));
    formula::set_cell_formula(wb, s, 4, 0, "=COUNTBLANK(A1:A4)");
    let _ = formula::recalculate_all(wb);
    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 2.0);
}

fn test_ga_formula_trig_and_angles() {
    assert(ga_near(eval_one("=SIN(RADIANS(30))").num, 0.5, 0.0001));
    assert(ga_near(eval_one("=COS(RADIANS(60))").num, 0.5, 0.0001));
    assert(ga_near(eval_one("=TAN(RADIANS(45))").num, 1.0, 0.0001));
    assert(ga_near(eval_one("=DEGREES(ASIN(0.5))").num, 30.0, 0.001));
    assert(ga_near(eval_one("=DEGREES(ACOS(0.5))").num, 60.0, 0.001));
    assert(ga_near(eval_one("=DEGREES(ATAN(1))").num, 45.0, 0.001));
    assert(ga_near(eval_one("=DEGREES(ATAN2(1, 1))").num, 45.0, 0.001));
}

fn test_ga_formula_log_exp_combin_permut() {
    assert(ga_near(eval_one("=LN(EXP(3))").num, 3.0, 0.0001));
    assert(ga_near(eval_one("=LOG10(1000)").num, 3.0, 0.0001));
    assert(ga_near(eval_one("=LOG(64, 2)").num, 6.0, 0.0001));
    assert(eval_one("=COMBIN(10, 3)").num == 120.0);
    assert(eval_one("=PERMUT(5, 2)").num == 20.0);
}

fn test_ga_formula_rounding_family_and_sign() {
    assert(eval_one("=SIGN(-42)+SIGN(0)+SIGN(9)").num == 0.0);
    assert(eval_one("=QUOTIENT(17, 5)").num == 3.0);
    assert(eval_one("=MROUND(13, 5)").num == 15.0);
    assert(eval_one("=EVEN(3.1)").num == 4.0);
    assert(eval_one("=ODD(4.1)").num == 5.0);
    assert(eval_one("=ROUNDUP(3.141, 2)").num == 3.15);
    assert(eval_one("=ROUNDDOWN(3.149, 2)").num == 3.14);
}

fn test_ga_formula_text_replace_rept_exact_char_code_clean() {
    assert(eval_one("=REPLACE(\"ABCDEF\", 3, 2, \"XY\")").text[..] == "ABXYEF");
    assert(eval_one("=REPT(\"ab\", 3)").text[..] == "ababab");
    assert(eval_one("=EXACT(\"GA\", \"GA\")").flag);
    assert(!eval_one("=EXACT(\"GA\", \"ga\")").flag);
    assert(eval_one("=CHAR(65)").text[..] == "A");
    assert(eval_one("=CODE(\"A\")").num == 65.0);
    assert(eval_one("=VALUE(\"123.45\")").num == 123.45);
}

fn test_ga_formula_date_edate_weekday_days_second() {
    assert(eval_one("=MONTH(EDATE(DATE(2026, 1, 15), 3))").num == 4.0);
    assert(eval_one("=DAYS(DATE(2026, 1, 15), DATE(2026, 1, 1))").num == 14.0);
    assert(eval_one("=WEEKDAY(DATE(2026, 1, 4))").num == 1.0); // Sunday = 1
    assert(eval_one("=SECOND(TIME(12, 34, 56))").num == 56.0);
    assert(eval_one("=TODAY()").num > 45000.0);
    assert(eval_one("=NOW()").num > 45000.0);
}

fn test_ga_formula_financial_pv_nper_zero_rate() {
    assert(ga_near(eval_one("=PV(0.05/12, 12, -1027.29)").num, 12000.0, 1.0));
    assert(ga_near(eval_one("=NPER(0, -100, 1200)").num, 12.0, 0.001));
    assert(eval_one("=PMT(0, 10, 1000)").num == -100.0);
    assert(eval_one("=PMT(0.05, 0, 1000)").kind == formula::VAL_ERROR);
}

fn test_ga_formula_logical_and_info_predicates() {
    assert(eval_one("=ISBLANK(A2)").flag);
    assert(eval_one("=ISNONTEXT(42)").flag);
    assert(!eval_one("=ISNONTEXT(\"hi\")").flag);
    assert(eval_one("=ISERROR(1/0)").flag);
    assert(eval_one("=ISLOGICAL(TRUE)").flag);
    assert(eval_one("=ISEVEN(42)").flag);
    assert(eval_one("=ISODD(43)").flag);
    assert(eval_one("=TYPE(\"hello\")").num == 2.0);
    assert(eval_one("=TYPE(NA())").num == 16.0);
    assert(eval_one("=N(TRUE)").num == 1.0);
}

fn test_ga_formula_ifs_switch_default_and_ifna_passthrough() {
    assert(eval_one("=IFS(FALSE, 1, FALSE, 2)").text[..] == "#N/A");
    assert(eval_one("=SWITCH(9, 1, \"a\", 2, \"b\", \"fallback\")").text[..] == "fallback");
    assert(eval_one("=IFNA(42, 99)").num == 42.0);
    assert(eval_one("=IFNA(1/0, 99)").text[..] == "#DIV/0!");
}
