import std;
import koffice_formula;

fn approx_eq(a: f64, b: f64, eps: f64) -> bool {
    return abs(a - b) <= eps;
}

fn test_formula_lookup_vlookup_hlookup_xlookup_index_match() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Lookup");
    // Table A1:C4: ID | Name | Price
    formula::set_cell_value(wb, s, 0, 0, formula::val_text("P1"));
    formula::set_cell_value(wb, s, 0, 1, formula::val_text("Alpha"));
    formula::set_cell_value(wb, s, 0, 2, formula::val_num(100.0));
    formula::set_cell_value(wb, s, 1, 0, formula::val_text("P2"));
    formula::set_cell_value(wb, s, 1, 1, formula::val_text("Beta"));
    formula::set_cell_value(wb, s, 1, 2, formula::val_num(250.0));
    formula::set_cell_value(wb, s, 2, 0, formula::val_text("P3"));
    formula::set_cell_value(wb, s, 2, 1, formula::val_text("Gamma"));
    formula::set_cell_value(wb, s, 2, 2, formula::val_num(400.0));

    formula::set_cell_formula(wb, s, 4, 0, "=VLOOKUP(\"P2\", A1:C3, 3, FALSE)");
    formula::set_cell_formula(wb, s, 4, 1, "=HLOOKUP(\"Beta\", B1:C2, 2, FALSE)");
    formula::set_cell_formula(wb, s, 4, 2, "=XLOOKUP(\"P3\", A1:A3, B1:B3, \"Missing\")");
    formula::set_cell_formula(wb, s, 5, 0, "=XLOOKUP(\"P9\", A1:A3, B1:B3, \"NotFound\")");
    formula::set_cell_formula(wb, s, 5, 1, "=INDEX(C1:C3, MATCH(\"P2\", A1:A3, 0))");
    formula::set_cell_formula(wb, s, 5, 2, "=ROWS(A1:C3)*10+COLUMNS(A1:C3)");
    formula::set_cell_formula(wb, s, 6, 0, "=ADDRESS(5, 3, 1)");
    let _ = formula::recalculate_all(wb);

    assert(formula::eval_coord(wb, s, 4, 0, 0).num == 250.0);
    assert(formula::eval_coord(wb, s, 4, 2, 0).text[..] == "Gamma");
    assert(formula::eval_coord(wb, s, 5, 0, 0).text[..] == "NotFound");
    assert(formula::eval_coord(wb, s, 5, 1, 0).num == 250.0);
    assert(formula::eval_coord(wb, s, 5, 2, 0).num == 33.0);
    assert(formula::eval_coord(wb, s, 6, 0, 0).text[..] == "$C$5");
}

fn test_formula_multicriteria_sumifs_countifs_stats_sumproduct() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Stats");
    // Region(A) | Cat(B) | Qty(C) | Price(D)
    formula::set_cell_value(wb, s, 0, 0, formula::val_text("East"));
    formula::set_cell_value(wb, s, 0, 1, formula::val_text("Tech"));
    formula::set_cell_value(wb, s, 0, 2, formula::val_num(10.0));
    formula::set_cell_value(wb, s, 0, 3, formula::val_num(20.0));

    formula::set_cell_value(wb, s, 1, 0, formula::val_text("East"));
    formula::set_cell_value(wb, s, 1, 1, formula::val_text("Tech"));
    formula::set_cell_value(wb, s, 1, 2, formula::val_num(30.0));
    formula::set_cell_value(wb, s, 1, 3, formula::val_num(15.0));

    formula::set_cell_value(wb, s, 2, 0, formula::val_text("West"));
    formula::set_cell_value(wb, s, 2, 1, formula::val_text("Tech"));
    formula::set_cell_value(wb, s, 2, 2, formula::val_num(50.0));
    formula::set_cell_value(wb, s, 2, 3, formula::val_num(10.0));

    formula::set_cell_value(wb, s, 3, 0, formula::val_text("East"));
    formula::set_cell_value(wb, s, 3, 1, formula::val_text("Home"));
    formula::set_cell_value(wb, s, 3, 2, formula::val_num(40.0));
    formula::set_cell_value(wb, s, 3, 3, formula::val_num(5.0));

    formula::set_cell_formula(wb, s, 5, 0, "=SUMIFS(C1:C4, A1:A4, \"East\", B1:B4, \"Tech\")");
    formula::set_cell_formula(wb, s, 5, 1, "=COUNTIFS(A1:A4, \"East\", C1:C4, \">=20\")");
    formula::set_cell_formula(wb, s, 5, 2, "=AVERAGEIFS(C1:C4, A1:A4, \"East\", B1:B4, \"Tech\")");
    formula::set_cell_formula(wb, s, 5, 3, "=MAXIFS(C1:C4, A1:A4, \"East\")");
    formula::set_cell_formula(wb, s, 6, 0, "=MINIFS(C1:C4, A1:A4, \"East\")");
    formula::set_cell_formula(wb, s, 6, 1, "=SUMPRODUCT(C1:C4, D1:D4)");
    formula::set_cell_formula(wb, s, 6, 2, "=MEDIAN(C1:C4)");
    formula::set_cell_formula(wb, s, 6, 3, "=LARGE(C1:C4, 2)+SMALL(C1:C4, 2)");
    formula::set_cell_formula(wb, s, 7, 0, "=STDEVP(10, 20, 30, 40)");
    formula::set_cell_formula(wb, s, 7, 1, "=PERCENTILE(C1:C4, 0.5)");
    formula::set_cell_formula(wb, s, 7, 2, "=RANK(40, C1:C4)");
    let _ = formula::recalculate_all(wb);

    assert(formula::eval_coord(wb, s, 5, 0, 0).num == 40.0);
    assert(formula::eval_coord(wb, s, 5, 1, 0).num == 2.0);
    assert(formula::eval_coord(wb, s, 5, 2, 0).num == 20.0);
    assert(formula::eval_coord(wb, s, 5, 3, 0).num == 40.0);
    assert(formula::eval_coord(wb, s, 6, 0, 0).num == 10.0);
    // 10*20 + 30*15 + 50*10 + 40*5 = 200 + 450 + 500 + 200 = 1350
    assert(formula::eval_coord(wb, s, 6, 1, 0).num == 1350.0);
    assert(formula::eval_coord(wb, s, 6, 2, 0).num == 35.0);
    assert(formula::eval_coord(wb, s, 6, 3, 0).num == 70.0);
    assert(approx_eq(formula::eval_coord(wb, s, 7, 0, 0).num, 11.180339, 0.001));
    assert(formula::eval_coord(wb, s, 7, 1, 0).num == 35.0);
    assert(formula::eval_coord(wb, s, 7, 2, 0).num == 2.0);
}

fn test_formula_financial_date_text_math_and_logical_info() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Fin");
    // Financial: PMT, PV, FV, NPV, IRR, SLN
    formula::set_cell_formula(wb, s, 0, 0, "=PMT(0.05/12, 12, 12000)");
    formula::set_cell_formula(wb, s, 0, 1, "=FV(0.1, 2, 0, -1000)");
    formula::set_cell_formula(wb, s, 0, 2, "=NPV(0.1, 110, 121)");
    formula::set_cell_formula(wb, s, 0, 3, "=IRR(-100, 55, 60.5)");
    formula::set_cell_formula(wb, s, 0, 4, "=SLN(10000, 1000, 9)");

    // Date & Time
    formula::set_cell_formula(wb, s, 1, 0, "=DATE(2026, 3, 15)");
    formula::set_cell_formula(wb, s, 1, 1, "=YEAR(A2)*10000+MONTH(A2)*100+DAY(A2)");
    formula::set_cell_formula(wb, s, 1, 2, "=DAY(EOMONTH(A2, 0))");
    formula::set_cell_formula(wb, s, 1, 3, "=DATEDIF(DATE(2020,1,1), DATE(2026,1,1), \"Y\")");
    formula::set_cell_formula(wb, s, 1, 4, "=NETWORKDAYS(DATE(2026,1,5), DATE(2026,1,9))");
    formula::set_cell_formula(wb, s, 1, 5, "=HOUR(TIME(14, 35, 20))*100+MINUTE(TIME(14, 35, 20))");

    // Text & Math & Logic/Info
    formula::set_cell_formula(wb, s, 2, 0, "=SUBSTITUTE(\"a-b-c\", \"-\", \":\")");
    formula::set_cell_formula(wb, s, 2, 1, "=TEXTJOIN(\",\", TRUE, \"A\", \"\", \"B\", \"C\")");
    formula::set_cell_formula(wb, s, 2, 2, "=PROPER(\"koffice enterprise ga\")");
    formula::set_cell_formula(wb, s, 2, 3, "=FIND(\"GA\", \"KOffice GA\")*10+SEARCH(\"ga\", \"KOffice GA\")");
    formula::set_cell_formula(wb, s, 2, 4, "=GCD(48, 18)*1000+LCM(12, 18)+FACT(5)");
    formula::set_cell_formula(wb, s, 2, 5, "=FLOOR(7.8, 0.5)+CEILING(7.2, 0.5)+INT(-3.2)+TRUNC(-3.8)");
    formula::set_cell_formula(wb, s, 3, 0, "=IFS(FALSE, 1, 5>2, 99, TRUE, 0)");
    formula::set_cell_formula(wb, s, 3, 1, "=SWITCH(2, 1, \"one\", 2, \"two\", \"other\")");
    formula::set_cell_formula(wb, s, 3, 2, "=IFNA(NA(), 777)");
    formula::set_cell_formula(wb, s, 3, 3, "=CHOOSE(3, 10, 20, 30, 40)");
    formula::set_cell_formula(wb, s, 3, 4, "=IF(AND(ISNUMBER(42), ISTEXT(\"x\"), ISNA(NA()), XOR(TRUE, FALSE)), 1, 0)");
    let _ = formula::recalculate_all(wb);

    assert(approx_eq(formula::eval_coord(wb, s, 0, 0, 0).num, -1027.29, 0.05));
    assert(approx_eq(formula::eval_coord(wb, s, 0, 1, 0).num, 1210.0, 0.01));
    assert(approx_eq(formula::eval_coord(wb, s, 0, 2, 0).num, 200.0, 0.01));
    assert(approx_eq(formula::eval_coord(wb, s, 0, 3, 0).num, 0.10, 0.001));
    assert(formula::eval_coord(wb, s, 0, 4, 0).num == 1000.0);

    assert(formula::eval_coord(wb, s, 1, 1, 0).num == 20260315.0);
    assert(formula::eval_coord(wb, s, 1, 2, 0).num == 31.0);
    assert(formula::eval_coord(wb, s, 1, 3, 0).num == 6.0);
    assert(formula::eval_coord(wb, s, 1, 4, 0).num == 5.0);
    assert(formula::eval_coord(wb, s, 1, 5, 0).num == 1435.0);

    assert(formula::eval_coord(wb, s, 2, 0, 0).text[..] == "a:b:c");
    assert(formula::eval_coord(wb, s, 2, 1, 0).text[..] == "A,B,C");
    assert(formula::eval_coord(wb, s, 2, 2, 0).text[..] == "Koffice Enterprise Ga");
    assert(formula::eval_coord(wb, s, 2, 3, 0).num == 99.0);
    assert(formula::eval_coord(wb, s, 2, 4, 0).num == 6156.0);
    assert(formula::eval_coord(wb, s, 2, 5, 0).num == 8.0);
    assert(formula::eval_coord(wb, s, 3, 0, 0).num == 99.0);
    assert(formula::eval_coord(wb, s, 3, 1, 0).text[..] == "two");
    assert(formula::eval_coord(wb, s, 3, 2, 0).num == 777.0);
    assert(formula::eval_coord(wb, s, 3, 3, 0).num == 30.0);
    assert(formula::eval_coord(wb, s, 3, 4, 0).num == 1.0);
}

fn test_formula_sparse_hash_index_20k_cells_scale() {
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Big");
    // Insert 20,000 cells (10,000 values + 10,000 dependent formulas) via O(1) sparse hash index!
    for r in 10000 {
        assert(formula::set_cell_value(wb, s, r, 0, formula::val_num(r + 1)));
    }
    for r in 10000 {
        let f = str("=A", r + 1, "*2");
        assert(formula::set_cell_formula(wb, s, r, 1, f[..]));
    }
    let recalced = formula::recalculate_all(wb);
    assert(recalced == 10000);
    assert(formula::eval_coord(wb, s, 0, 1, 0).num == 2.0);
    assert(formula::eval_coord(wb, s, 9999, 1, 0).num == 20000.0);
}
