import std;
import koffice_formula;
import koffice_opc;
import koffice_xlsx;

fn test_formula_constant_syntax_is_rectangular_and_literal_only() {
    let invalid: const u8[:][11] = ["{}","{1,}","{,1}","{1,,2}","{1;2,3}","{1,2;3}","{(1),2}","{1+2,3}",
                                      "IF(FALSE,{A1},1)","{--1,2}","{{1,2},{3,4}}"];
    for raw in invalid {
        var bad = formula::Syntax { .. };
        assert(!formula::check_syntax(raw,bad));
    }
    var problem = formula::Syntax { .. };
    assert(!formula::check_syntax("{1,2;3}",problem) && problem.offset == 6);
    var valid = formula::Syntax { .. };
    assert(formula::check_syntax("""{ -1.25 , +2e3 ; FALSE , "a,""中"";b" }""",valid));
}

fn test_formula_constant_caches_reopen_and_transpose() {
    var book = opc::Book { .. };
    var zip: u8[>..] = [];
    assert(markup::create_blank_xlsx(zip) && opc::open(zip[..],book));
    assert(xlsx_ops::set_cell_formula(book,"Sheet1","A1","""{TRUE,FALSE;1,""}"""));
    assert(xlsx_ops::set_cell_formula(book,"Sheet1","C1","TRANSPOSE({1,2;3,4})"));
    assert(xlsx_ops::set_cell_formula(book,"Sheet1","E1","SUM({1,2}*{3,4})"));
    assert(xlsx_ops::set_cell_formula(book,"Sheet1","F1","{1}"));
    assert(xlsx_ops::set_cell_formula(book,"Sheet1","G1","{1;2}+{3,4}"));
    var report: u8[>..] = [];
    assert(xlsx_ops::calculate_report(book,report) == "");
    let part = "xl/worksheets/sheet1.xml";
    let xml = opc::read(book,part);
    assert(find(xml,"""<c r="A1" t="b"><f ref="A1:B2" t="array">{TRUE,FALSE;1,""}</f><v>1</v>""") >= 0);
    assert(find(xml,"""<c r="B2" t="str"><v></v></c>""") >= 0);
    assert(find(xml,"""<c r="D1"><v>3</v></c>""") >= 0);
    assert(find(xml,"<f>SUM({1,2}*{3,4})</f><v>11</v>") >= 0);
    assert(find(xml,"""<f ref="F1" t="array">{1}</f><v>1</v>""") >= 0);
    assert(find(xml,"""<c r="H2"><v>6</v></c>""") >= 0);
    var saved: u8[>..] = [];
    var reopened = opc::Book { .. };
    var again: u8[>..] = [];
    assert(opc::save_book(book,saved) && opc::open(saved[..],reopened));
    assert(xlsx_ops::calculate_report(reopened,again) == "");
    assert(report[..] == again[..] && xml == opc::read(reopened,part));
}

fn test_formula_constant_limit_does_not_write_partial_caches() {
    var book = opc::Book { .. };
    var zip: u8[>..] = [];
    assert(markup::create_blank_xlsx(zip) && opc::open(zip[..],book));
    var expr = str("{0");
    for i in 1024 { expr.append(",1"); }
    expr.push('}');
    assert(xlsx_ops::set_cell_formula(book,"Sheet1","A1",expr[..]));
    let before = str(opc::read(book,"xl/worksheets/sheet1.xml"));
    var report = str("previous");
    assert(xlsx_ops::calculate_report(book,report) == formula::SPILL_LIMIT);
    assert(report.len == 0 && before[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
}
