import std;
import koffice_docx;
import koffice_xlsx;

fn table_ref_test(src: const u8[:], expected: const u8[:], context: i64, remove: bool = false, resize: bool = false,
                  replacement: const u8[:] = "Units") -> const u8[:] {
    var old = ooxml::Table { .. };
    old.name.append("Sales");
    old.display_name.append("Sales");
    ooxml::append_table_column(old,"Qty");
    var table = ooxml::Table { .. };
    table.name.append("Orders");
    table.display_name.append("Orders");
    ooxml::append_table_column(table,replacement);
    table.totals_row = resize;
    var plan = xlsx_ops::TableRefPlan { remove: remove, .. };
    assert(xlsx_ops::prepare_table_refs(old,table,plan));
    var out: u8[>..] = [];
    let error = xlsx_ops::table_formula(src,"Sheet1",context,table,plan,out);
    if error.len == 0 { assert(out[..] == expected); }
    return error;
}

fn test_table_reference_quoted_strings_and_workbooks() {
    let src = "=CONCAT(\"Sales[Qty]\",SUM(sales[[#Data],[Qty]]),'Sheet1'!Sales[@Qty],'[Book.xlsx]Sheet1'!Sales[Qty])";
    let expected = "=CONCAT(\"Sales[Qty]\",SUM(Orders[[#Data],[Units]]),'Sheet1'!Orders[@Units],'[Book.xlsx]Sheet1'!Sales[Qty])";
    assert(table_ref_test(src,expected,-1) == "");
    let external = "[1]Sheet1!Sales[Qty]+Sheet2!Sales[Qty]+Other[Qty]";
    assert(table_ref_test(external,external,1,true) == "");
    assert(table_ref_test("Sheet1:Sheet2!Sales[Qty]","",0) == xlsx_ops::TABLE_REWRITE);
}

fn test_table_reference_local_context() {
    assert(table_ref_test("[@Qty]+[Qty]","[@Units]+[Units]",1) == "");
    assert(table_ref_test("[@Qty]","[@Qty]",0) == "");
    assert(table_ref_test("[@Qty]","",-1) == xlsx_ops::TABLE_REWRITE);
    assert(table_ref_test("[@Qty]","",1,false,true) == xlsx_ops::TABLE_REWRITE);
    assert(table_ref_test("[@Qty]","",1,true) == xlsx_ops::TABLE_REFERENCED);
    assert(table_ref_test("SUM(Sales[Qty])","",0,true) == xlsx_ops::TABLE_REFERENCED);
}

fn test_table_reference_escaped_and_nested_column_names() {
    assert(table_ref_test("Sales[Qty]","Orders['#Number]",0,false,false,"#Number") == "");
    assert(table_ref_test("Sales[Qty]","",0,false,false,"a,b") == xlsx_ops::TABLE_REWRITE);
    assert(table_ref_test("Sales[[#Data],[Qty]]","Orders[[#Data],[a,b]]",0,false,false,"a,b") == "");
    assert(table_ref_test("Sales[[Qty]:[Qty]]","Orders[[Q''ty]:[Q''ty]]",0,false,false,"Q'ty") == "");
    assert(table_ref_test("Sales[Q'ty]","Orders[Units]",0) == "");
    assert(table_ref_test("Sales[Qty","",0) == xlsx_ops::FORMULA_INVALID);
}
