import std;
import koffice_formula;
import koffice_opc;
import koffice_xlsx;

fn test_formula_criteria_types_and_expanded_dependencies() {
    var wb = formula::Workbook { .. };
    formula::add_sheet(wb,"Data");
    formula::add_sheet(wb,"Prices");
    formula::set_cell_formula(wb,0,0,3,"SUMIF(A1:A6,1,Prices!B1)");
    formula::set_cell_formula(wb,0,1,3,"AVERAGEIF(A1:A6,\"1\",Prices!B1:B2)");
    formula::set_cell_formula(wb,0,2,3,"COUNTIF(A1:A6,\"<>1\")");
    formula::set_cell_formula(wb,0,3,3,"COUNTIF(A1:A100000,\"\")");
    formula::set_cell_formula(wb,0,4,3,"SUMIF(A1:A6,TRUE,Prices!B1)");
    formula::set_cell_value(wb,0,0,0,formula::val_bool(true));
    formula::set_cell_value(wb,0,1,0,formula::val_text("1"));
    formula::set_cell_value(wb,0,2,0,formula::val_num(1.0));
    formula::set_cell_value(wb,0,3,0,formula::val_err("#N/A"));
    formula::set_cell_value(wb,0,4,0,formula::val_text(""));
    formula::set_cell_value(wb,1,0,1,formula::val_err("#DIV/0!"));
    formula::set_cell_value(wb,1,1,1,formula::val_num(5.0));
    formula::set_cell_formula(wb,1,2,1,"18+2");
    var plan = formula::Calculation { .. };
    assert(formula::calculate(wb,plan) == "");
    assert(wb.cells[0].cached.num == 20.0 && wb.cells[1].cached.num == 20.0);
    assert(wb.cells[2].cached.num == 4.0 && wb.cells[3].cached.num == 99995.0);
    assert(wb.cells[4].cached.kind == formula::VAL_ERROR && wb.cells[4].cached.text[..] == "#DIV/0!");
}

fn test_formula_criteria_atomic_failure() {
    let exprs: const u8[:][5] = ["COUNTIF(A1:A4,\"a*\")","SUMIF(A1:A5,#N/A)","AVERAGEIF(A1,1,2)",
                                 "SUMIF(A1:A2,1,B1048576)","COUNTIF(A1:A100001,1)"];
    let errors: const u8[:][5] = ["use.office.spreadsheet_formula_countif_criteria_unsupported",
                                  "use.office.spreadsheet_formula_sumif_criteria_unsupported",
                                  "use.office.spreadsheet_formula_averageif_range_unsupported",
                                  formula::SPILL_LIMIT,formula::SPILL_LIMIT];
    for expr,i in exprs {
        var book = opc::Book { .. };
        var zip: u8[>..] = [];
        assert(markup::create_blank_xlsx(zip) && opc::open(zip[..],book));
        assert(xlsx_ops::set_cell_formula(book,"Sheet1","C1","1+2"));
        assert(xlsx_ops::set_cell_formula(book,"Sheet1","D1",expr));
        let before = str(opc::read(book,"xl/worksheets/sheet1.xml"));
        var report = str("previous");
        assert(xlsx_ops::calculate_report(book,report) == errors[i]);
        assert(report.len == 0 && before[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
    }
}
