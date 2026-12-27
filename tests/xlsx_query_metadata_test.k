import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_query_cell_includes_merge_validation_and_formula_metadata() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1"><v>4</v></c><c r="B1"><f>A1+1</f><v>5</v></c></row></sheetData>
          <mergeCells count="1"><mergeCell ref="A1:B2"/></mergeCells>
          <dataValidations count="2">
            <dataValidation type="whole" sqref="D1:D3"><formula1>1</formula1><formula2>9</formula2></dataValidation>
            <dataValidation type="list" sqref="D4 B1:B3"><formula1>"4,5"</formula1></dataValidation>
          </dataValidations>
        </worksheet>
    """));
    var cells: u8[>..] = [];
    var count = 0;
    assert(ooxml::query_json(book,"cell",10,cells,count) && count == 2);
    var anchor: u8[>..] = [];
    var covered: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/A1",0,anchor));
    assert(ooxml::get_node_json(book,"/Sheet1/B1",0,covered));
    assert(cells[..] == str(anchor[..],",",covered[..])[..]);
    assert(find(anchor[..],"\"mergeAnchor\":\"true\"") >= 0 && find(anchor[..],"dataValidation") < 0);
    assert(find(covered[..],"\"merge\":\"A1:B2\"") >= 0 && find(covered[..],"\"mergeAnchor\":\"false\"") >= 0);
    assert(find(covered[..],"\"validationType\":\"list\"") >= 0);
    assert(find(covered[..],"\"dataValidation\":\"/Sheet1/dataValidation[2]\"") >= 0);
    assert(find(covered[..],"\"formula\":\"A1+1\"") >= 0 && find(covered[..],"\"formulaCached\":\"true\"") >= 0);
    assert(ooxml::query_json(book,"cell",1,cells,count) && count == 2 && cells[..] == anchor[..]);
}

fn test_query_cell_membership_is_local_to_worksheet() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","预算"));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1"><v>8</v></c></row></sheetData>
          <mergeCells count="1"><mergeCell ref="A1:A3"/></mergeCells>
        </worksheet>
    """));
    assert(opc::set_part(book,"xl/worksheets/sheet2.xml","""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1" t="b"><v>1</v></c></row></sheetData>
          <dataValidations count="1"><dataValidation type="custom" sqref="A1"><formula1>TRUE</formula1></dataValidation></dataValidations>
        </worksheet>
    """));
    var cells: u8[>..] = [];
    var count = 0;
    assert(ooxml::query_json(book,"cell",10,cells,count) && count == 2);
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/A1",0,first));
    assert(ooxml::get_node_json(book,"/预算/A1",0,second));
    assert(cells[..] == str(first[..],",",second[..])[..]);
    assert(find(first[..],"dataValidation") < 0 && find(second[..],"mergeAnchor") < 0);
    assert(find(second[..],"\"dataValidation\":\"/预算/dataValidation[1]\"") >= 0);
    assert(find(second[..],"\"valueType\":\"Boolean\"") >= 0);
}
