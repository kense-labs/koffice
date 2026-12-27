import std;
import koffice_opc;
import koffice_xlsx;

fn calculation_input(book: opc::Book&, cells: const u8[:]) {
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    if book.parts.len == 0 { assert(opc::open(blank[..],book)); }
    let sheet = str("<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><dimension ref=\"A1\"/><sheetData><row r=\"1\">",cells,"</row></sheetData></worksheet>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",sheet[..]));
}

fn test_native_calculation_order_values_and_metadata() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(result[..] == """{"formulaCount":0,"spillCellCount":0,"calculationOrder":[],"cells":[]}""");
    calculation_input(book,"""<c r="A1" s="3"><f>IF(FALSE,C1,B1)</f><v>99</v><extLst/></c><c r="B1"><f>D1+C1</f></c><c r="C1"><f>3</f></c><c r="D1"><f>2</f></c><c r="E1"><f>1/0</f></c><c r="F1"><f>A1=5</f></c><c r="G1"><f>"A&amp;B"</f></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"""[{"sheet":"Sheet1","column":3,"row":1},{"sheet":"Sheet1","column":4,"row":1},{"sheet":"Sheet1","column":2,"row":1},{"sheet":"Sheet1","column":1,"row":1}""") >= 0);
    assert(find(result[..],"""{"type":"error","error":"division-by-zero"}""") >= 0);
    assert(find(result[..],"""{"type":"boolean","value":true}""") >= 0);
    assert(find(result[..],"""{"type":"text","value":"A&B"}""") >= 0);
    let xml = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(xml,"""<c r="A1" s="3"><f>IF(FALSE,C1,B1)</f><v>5</v><extLst/></c>""") >= 0);
    assert(find(xml,"""<c r="E1" t="e"><f>1/0</f><v>#DIV/0!</v></c>""") >= 0);
}

fn test_native_calculation_rejects_unknown_and_cycle_atomically() {
    let formulas: const u8[:][4] = ["IFERROR(ZZZ(),1)","B1","1+","MIN()"];
    let errors: const u8[:][4] = ["function_unsupported","cycle","invalid","function_arity"];
    for expr,i in formulas {
        var book = opc::Book { .. };
        var result = str("stale");
        calculation_input(book,str("<c r=\"A1\"><f>",expr,"</f><v>40</v></c><c r=\"B1\"><f>A1</f><v>40</v></c>")[..]);
        let before = str(opc::read(book,"xl/worksheets/sheet1.xml"));
        assert(xlsx_ops::calculate_report(book,result) == str("use.office.spreadsheet_formula_",errors[i])[..]);
        assert(result.len == 0 && before[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
    }
}

fn test_native_calculation_sequence_spill_and_collision() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1"><f>SEQUENCE(2,3)</f></c><c r="E1"><f>B1+1</f></c>""");
    for i in 2 {
        assert(xlsx_ops::calculate_report(book,result).len == 0);
        assert(find(result[..],"""{"formulaCount":2,"spillCellCount":5""") >= 0);
        assert(find(result[..],"""{"type":"array","rows":[[{"type":"number","value":"1"}""") >= 0);
        let xml = opc::read(book,"xl/worksheets/sheet1.xml");
        assert(find(xml,"""<f ref="A1:C2" t="array">SEQUENCE(2,3)</f><v>1</v>""") >= 0);
        assert(find(xml,"""<c r="C2"><v>6</v></c>""") >= 0);
        assert(find(xml,"""<f>B1+1</f><v>3</v>""") >= 0);
        assert(find(xml,"""<dimension ref="A1:E2"/>""") >= 0);
    }
    calculation_input(book,"""<c r="A1"><f>SEQUENCE(2,3)</f></c><c r="B1"><v>777</v></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"""{"type":"error","error":"spill"}""") >= 0);
    assert(find(opc::read(book,"xl/worksheets/sheet1.xml"),"<v>777</v>") >= 0);
}

fn test_recalculation_storage_guards_and_cache_attributes() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    let invalid: const u8[:][2] = [
        """<c r="A1"><vendor:f xmlns:vendor="urn:vendor">1+2</vendor:f><v>777</v></c>""",
        """<c r="A1"><f>1</f><v>888</v></c><c r="A1"><v>999</v></c>""",
    ];
    for fragment in invalid {
        calculation_input(book,fragment);
        let before = str(opc::read(book,"xl/worksheets/sheet1.xml"));
        assert(xlsx_ops::calculate_report(book,result) == "use.office.spreadsheet_formula_storage_invalid");
        assert(result.len == 0 && before[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
    }
    calculation_input(book,"""<c r="A1"><f>12E+2</f><v extra="keep">9</v></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(opc::read(book,"xl/worksheets/sheet1.xml"),"""<v extra="keep">1200</v>""") >= 0);
}

fn test_native_calculation_decimal_and_lazy_calls() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1"><f>IF(FALSE,ZZZ(),0.3)</f></c><c r="B1"><f>1e-2</f></c><c r="C1"><f>B1&amp;":"</f></c><c r="D1"><f>SEQUENCE(0)</f></c><c r="E1"><f>1e-12</f></c><c r="F1"><f>10000000000000000000</f></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    let xml = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(xml,"<v>0.3</v>") >= 0 && find(xml,"<v>0.01</v>") >= 0);
    assert(find(xml,"<v>0.000000000001</v>") >= 0 && find(xml,"<v>10000000000000000000</v>") >= 0);
    assert(find(xml,"<v>0.01:</v>") >= 0 && find(xml,"<v>#VALUE!</v>") >= 0);
}

fn test_native_recalculation_metadata_and_function_context() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1" t="b"><v>1</v></c><c r="B1"><f>SUM(TRUE,"2",A1)</f></c><c r="C1"><f>SUM(ROW(),COLUMN())</f></c><c r="D1"><f>LEFT("A😀B",2)</f></c><c r="E1"><f>LEN("A😀B")</f></c><c r="F1"><f>"a"="A"</f></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    let xml = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(xml,"""<f>SUM(TRUE,"2",A1)</f><v>3</v>""") >= 0);
    assert(find(xml,"""<f>SUM(ROW(),COLUMN())</f><v>4</v>""") >= 0);
    assert(find(xml,"""<f>LEFT("A😀B",2)</f><v>A😀</v>""") >= 0);
    assert(find(xml,"""<f>LEN("A😀B")</f><v>3</v>""") >= 0);
    assert(find(xml,"""<f>"a"="A"</f><v>1</v>""") >= 0);
    let wb = opc::read(book,"xl/workbook.xml");
    assert(find(wb,"calcCompleted=\"1\"") >= 0 && find(wb,"fullCalcOnLoad=\"0\"") >= 0 && find(wb,"forceFullCalc=\"0\"") >= 0);
}

fn test_array_formula_change_and_removal_are_atomic() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    let part = "xl/worksheets/sheet1.xml";
    calculation_input(book,"""<c r="A1"><f>SEQUENCE(D1,2)</f></c><c r="D1"><v>2</v></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"\"spillRange\":\"A1:B2\"") >= 0);
    let before = str(opc::read(book,part));
    let patch = xlsx_ops::CellFormat { .. };
    var edit = xlsx_ops::CellEditResult { .. };
    var node: u8[>..] = [];
    var handled = false;
    let code = "use.office.spreadsheet_formula_spill_cell_read_only";
    assert(xlsx_ops::set_cells(book,"/Sheet1/B2",patch,xlsx_ops::NUMBER_VALUE,"9",-1,edit,node) == code);
    assert(xlsx_ops::remove_spill_anchor(book,"/Sheet1/B2",handled) == code);
    assert(!handled && before[..] == opc::read(book,part));
    assert(xlsx_ops::set_cells(book,"/Sheet1/D1",patch,xlsx_ops::NUMBER_VALUE,"1",-1,edit,node).len == 0);
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"\"spillRange\":\"A1:B1\"") >= 0);
    assert(find(opc::read(book,part),"r=\"B2\"") < 0 && find(opc::read(book,part),"r=\"A2\"") < 0);
    var copied = opc::Book { .. };
    opc::clone_book(book,copied);
    node.clear();
    assert(xlsx_ops::set_cells(book,"/Sheet1/A1",patch,xlsx_ops::NUMBER_VALUE,"9",-1,edit,node).len == 0);
    assert(find(opc::read(book,part),"r=\"B1\"") < 0 && find(opc::read(book,part),"<v>9</v>") >= 0);
    assert(xlsx_ops::remove_spill_anchor(copied,"/Sheet1/A1",handled).len == 0 && handled);
    let sheet = opc::read(copied,part);
    assert(find(sheet,"r=\"A1\"") < 0 && find(sheet,"r=\"B1\"") < 0 && find(sheet,"r=\"D1\"") >= 0);
}

fn test_recalculation_broadcasts_range_operands() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1"><v>2</v></c><c r="B1"><v>3</v></c><c r="C1"><f>A1:B1*2+1</f></c><c r="E1"><f>ROUND(-2.5,0)</f></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"\"spillRange\":\"C1:D1\"") >= 0);
    assert(find(result[..],"""[{"type":"number","value":"5"},{"type":"number","value":"7"}]""") >= 0);
    let sheet = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(sheet,"<v>-3</v>") >= 0 && find(sheet,"<v>7</v>") >= 0);
}

fn test_native_sparse_aggregates_use_real_formula_dependencies() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1"><f>SUM(B:B)</f></c><c r="B1"><f>12.3</f></c><c r="C1"><f>AVERAGE(B1:B1048576)</f></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"""[{"sheet":"Sheet1","column":2,"row":1},{"sheet":"Sheet1","column":1,"row":1}""") >= 0);
    let xml = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(xml,"<f>SUM(B:B)</f><v>12.3</v>") >= 0);
    assert(find(xml,"<f>AVERAGE(B1:B1048576)</f><v>12.3</v>") >= 0);
    calculation_input(book,"""<c r="A1"><f>SUM(A:A)</f></c>""");
    assert(xlsx_ops::calculate_report(book,result) == "use.office.spreadsheet_formula_cycle");
}

fn test_spill_text_and_blank_child_caches_roundtrip() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1"><f>TRANSPOSE(D1:D2)</f></c><c r="D1"><f>"x"</f></c><c r="E1"><f>G1:H1</f></c><c r="G1"><f>5</f></c><c r="H1"><f>"text"</f></c>""");
    for i in 2 {
        assert(xlsx_ops::calculate_report(book,result).len == 0);
        let xml = opc::read(book,"xl/worksheets/sheet1.xml");
        assert(find(xml,"""<c r="B1"><v></v></c>""") >= 0);
        assert(find(xml,"""<c r="F1" t="str"><v>text</v></c>""") >= 0);
    }
}

fn test_selected_array_branches_and_nested_reductions() {
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    calculation_input(book,"""<c r="A1"><v>2</v></c><c r="B1"><v>3</v></c><c r="C1"><f>SUM(A1:B1*A1:B1)</f></c><c r="D1"><f>IF(FALSE,A1:B1,5)</f></c><c r="E1"><f>IF(TRUE,ABS(-A1:B1),9)</f></c><c r="G1"><f>SUM(ABS(-A1:B1))</f></c>""");
    assert(xlsx_ops::calculate_report(book,result).len == 0);
    assert(find(result[..],"\"spillCellCount\":1") >= 0);
    let xml = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(xml,"<f>SUM(A1:B1*A1:B1)</f><v>13</v>") >= 0);
    assert(find(xml,"<f>IF(FALSE,A1:B1,5)</f><v>5</v>") >= 0);
    assert(find(xml,"<f>SUM(ABS(-A1:B1))</f><v>5</v>") >= 0);
    assert(find(xml,"""<c r="F1"><v>3</v></c>""") >= 0);
}
