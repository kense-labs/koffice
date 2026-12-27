import std;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xlsx;

fn reference_workbook(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_table(book,"/Sheet1",true,edit,table,filter) == "");
    table.name.append("Orders");
    table.refs.append("A1:C3");
    ooxml::append_table_column(table,"Qty");
    ooxml::append_table_column(table,"Price");
    ooxml::append_table_column(table,"Net");
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == "");
    var name = xlsx_ops::NamedPatch { .. };
    var selected = ooxml::NamedSelector { .. };
    var value = ooxml::NamedValue { .. };
    name.name.append("NetSales");
    name.reference.append("Sheet1!$C$2:$C$3");
    assert(xlsx_ops::edit_named_range(book,xlsx_ops::NAME_ADD,"/",name,selected,value) == "");
}

fn test_structured_table_selector_recognizes_only_complete_tokens() {
    var valid = formula::Syntax { .. };
    assert(formula::check_syntax("SUM(Sheet1!Orders[[#Data],[Qty]:[Price]])+[@Price]",valid));
    var incomplete = formula::Syntax { .. };
    assert(!formula::check_syntax("SUM(Orders[[Qty]:[Price])",incomplete));
    var escaped = formula::Structured { .. };
    assert(formula::structured_selector("[#Data],[Unit '] Price]:[Total, tax]",escaped));
    assert(escaped.data && escaped.first[..] == "Unit ] Price" && escaped.last[..] == "Total, tax");
    var totals = formula::Structured { .. };
    assert(formula::structured_selector("#Totals",totals));
    let a,b,ok = formula::structured_rows(totals,1,5,true,true,2);
    assert(ok && a == 5 && b == 5);
}

fn test_structured_local_formula_dependency_and_reopen() {
    var book = opc::Book { .. };
    reference_workbook(book);
    let expressions: const u8[:][8] = [
        "SUM(netsales)","2+1","10","[@Qty]*[@Price]","2","20","Orders[@Qty]*Orders[@Price]","SUM(Orders[[Qty]:[Price]])"
    ];
    let cells: const u8[:][8] = ["D1","A2","B2","C2","A3","B3","C3","D2"];
    for i in cells.len { assert(xlsx_ops::set_cell_formula(book,"Sheet1",cells[i],expressions[i])); }
    var report: u8[>..] = [];
    assert(xlsx_ops::calculate_report(book,report) == "");
    let part = "xl/worksheets/sheet1.xml";
    let xml = opc::read(book,part);
    assert(find(xml,"<f>SUM(netsales)</f><v>70</v>") >= 0);
    assert(find(xml,"<f>SUM(Orders[[Qty]:[Price]])</f><v>35</v>") >= 0);
    assert(find(xml,"<f>[@Qty]*[@Price]</f><v>30</v>") >= 0);
    var bytes: u8[>..] = [];
    var next = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],next));
    assert(xlsx_ops::set_cell_formula(next,"Sheet1","B2","11"));
    assert(xlsx_ops::calculate_report(next,report) == "");
    assert(find(opc::read(next,part),"<f>SUM(netsales)</f><v>73</v>") >= 0);
}

fn test_structured_unsupported_and_cyclic_references_are_atomic() {
    let invalid: const u8[:][5] = ["Orders[Missing]","Orders[#Totals]","SUM(Orders[[Qty],[Net]])",
                                    "SUM(Orders[[Net]:[Qty]])","SUM(Orders[Net])"];
    for f,i in invalid {
        var book = opc::Book { .. };
        reference_workbook(book);
        assert(xlsx_ops::set_cell_formula(book,"Sheet1","C2",f));
        let before = str(opc::read(book,"xl/worksheets/sheet1.xml"));
        var report = str("stale");
        let code = xlsx_ops::calculate_report(book,report);
        let expected = if i == 4 { "use.office.spreadsheet_formula_cycle" } else { xlsx_ops::UNKNOWN_STRUCTURED };
        assert(code == expected);
        assert(report.len == 0 && before[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
    }
}
