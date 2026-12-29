import std;
import koffice_formula;

fn eval_one(wb: formula::Workbook&, s: i64, row: i64, expr: const u8[:]) -> formula::Value {
    assert(formula::set_cell_formula(wb, s, row, 2, expr));
    let _ = formula::recalculate_all(wb);
    return formula::eval_coord(wb, s, row, 2, 0);
}

fn test_wps_extended_text_math_financial_date_stats() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "WPS");
    assert(formula::set_cell_value(wb, s, 0, 0, formula::val_num(10.0)));
    assert(formula::set_cell_value(wb, s, 1, 0, formula::val_num(20.0)));
    assert(formula::set_cell_value(wb, s, 2, 0, formula::val_num(20.0)));
    assert(formula::set_cell_value(wb, s, 3, 0, formula::val_num(40.0)));

    var v = formula::Value { .. };
    // Text functions
    v = eval_one(wb, s, 0, "=TEXTBEFORE(\"alpha-beta-gamma\",\"-\",2)");
    assert(v.kind == formula::VAL_TEXT && v.text[..] == "alpha-beta");
    v = eval_one(wb, s, 1, "=TEXTAFTER(\"alpha-beta-gamma\",\"-\",-1)");
    assert(v.kind == formula::VAL_TEXT && v.text[..] == "gamma");
    v = eval_one(wb, s, 2, "=ROMAN(2026)");
    assert(v.kind == formula::VAL_TEXT && v.text[..] == "MMXXVI");
    v = eval_one(wb, s, 3, "=ARABIC(\"MMXXVI\")");
    assert(v.kind == formula::VAL_NUMBER && v.num == 2026.0);
    v = eval_one(wb, s, 4, "=UNICODE(UNICHAR(20013))");
    assert(v.kind == formula::VAL_NUMBER && v.num == 20013.0);
    v = eval_one(wb, s, 5, "=ENCODEURL(\"a b&c\")");
    assert(v.kind == formula::VAL_TEXT && v.text[..] == "a%20b%26c");

    // Hyperbolic & bitwise math
    v = eval_one(wb, s, 6, "=ASINH(SINH(1.5))");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 1.5) < 1e-9);
    v = eval_one(wb, s, 7, "=FACTDOUBLE(6)");
    assert(v.kind == formula::VAL_NUMBER && v.num == 48.0);
    v = eval_one(wb, s, 8, "=SUMSQ(3,4)");
    assert(v.kind == formula::VAL_NUMBER && v.num == 25.0);
    v = eval_one(wb, s, 9, "=BITXOR(BITOR(1,2),BITAND(3,1))");
    assert(v.kind == formula::VAL_NUMBER && v.num == 2.0);
    v = eval_one(wb, s, 10, "=BITLSHIFT(3,4)");
    assert(v.kind == formula::VAL_NUMBER && v.num == 48.0);

    // Date functions
    v = eval_one(wb, s, 11, "=ISOWEEKNUM(DATE(2026,1,1))");
    assert(v.kind == formula::VAL_NUMBER && v.num == 1.0);
    v = eval_one(wb, s, 12, "=WORKDAY(DATE(2026,1,2),1)"); // Fri -> Mon 2026-01-05
    let mon = eval_one(wb, s, 13, "=DATE(2026,1,5)");
    assert(v.kind == formula::VAL_NUMBER && v.num == mon.num);

    // Financial functions
    v = eval_one(wb, s, 14, "=EFFECT(0.12,12)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 0.12682503013) < 1e-6);
    v = eval_one(wb, s, 15, "=NOMINAL(EFFECT(0.12,12),12)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 0.12) < 1e-6);
    v = eval_one(wb, s, 16, "=SYD(30000,7500,10,1)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 4090.90909) < 1e-3);
    v = eval_one(wb, s, 17, "=IPMT(0.1/12,1,36,8000)+PPMT(0.1/12,1,36,8000)-PMT(0.1/12,36,8000)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num) < 1e-6);
    v = eval_one(wb, s, 18, "=RATE(48,-200,8000)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 0.00770147) < 1e-5);

    // Statistics & Info
    v = eval_one(wb, s, 19, "=RANK.AVG(20,A1:A4)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 2.5) < 1e-9);
    v = eval_one(wb, s, 20, "=AVEDEV(10,20,30,40)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 10.0) < 1e-9);
    v = eval_one(wb, s, 21, "=DEVSQ(4,5,8,7,11,4,3)");
    assert(v.kind == formula::VAL_NUMBER && abs(v.num - 48.0) < 1e-9);
    v = eval_one(wb, s, 22, "=ERROR.TYPE(1/0)");
    assert(v.kind == formula::VAL_NUMBER && v.num == 2.0);
    v = eval_one(wb, s, 23, "=ISERR(1/0)");
    assert(v.kind == formula::VAL_BOOL && v.flag);
    v = eval_one(wb, s, 24, "=ISERR(NA())");
    assert(v.kind == formula::VAL_BOOL && !v.flag);
}
