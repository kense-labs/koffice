import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const RELATED_SHEET: const u8[:] = "xl/worksheets/sheet1.xml";
const RELATED_TABLE: const u8[:] = "xl/tables/table1.xml";

fn related_grid(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_table(book,"/Sheet1",true,edit,table,filter) == "");
    table.name.append("Sales");
    table.refs.append("B2:C5");
    ooxml::append_table_column(table,"Name");
    ooxml::append_table_column(table,"Qty");
    assert(ooxml::append_filter_json("{\"column\":1,\"criteria\":{\"type\":\"values\",\"values\":[\"4\"]}}",filter) == "");
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == "");
}

fn test_shift_table_insertion_preserves_filter_and_column_identity() {
    var book = opc::Book { .. };
    related_grid(book);
    assert(xlsx_ops::shift_columns(book,"Sheet1",2,1));
    let src = opc::read(book,RELATED_TABLE);
    assert(find(src,"ref=\"B2:D5\"") > 0);
    assert(find(src,"colId=\"2\"") > 0 && find(src,"val=\"4\"") > 0);
    assert(find(src,"id=\"2\" name=\"Qty\"") > 0);
    assert(find(src,"id=\"3\" name=\"Column3\"") > 0);
    assert(find(opc::read(book,RELATED_SHEET),">Column3<") > 0);
    assert(xlsx_ops::shift_columns(book,"Sheet1",2,-1));
    let restored = opc::read(book,RELATED_TABLE);
    assert(find(restored,"ref=\"B2:C5\"") > 0);
    assert(find(restored,"colId=\"1\"") > 0 && find(restored,"Column3") < 0);
}

fn test_shift_protects_table_header_and_referenced_columns_atomically() {
    var book = opc::Book { .. };
    related_grid(book);
    let old = str(opc::read(book,RELATED_SHEET));
    let at = find(old[..],"</sheetData>");
    let updated = str(old[..at],"<row r=\"7\"><c r=\"F7\"><f>SUM(Sales[Qty])</f></c></row>",old[at..]);
    assert(opc::set_part(book,RELATED_SHEET,updated[..]));
    let table = str(opc::read(book,RELATED_TABLE));
    var path: u8[>..] = [];
    assert(xlsx_ops::shift_structure(book,"/Sheet1",true,2,1,false,path) == "use.office.spreadsheet_table_header_deleted");
    assert(!xlsx_ops::shift_columns(book,"Sheet1",2,-1));
    assert(opc::read(book,RELATED_SHEET) == updated[..]);
    assert(opc::read(book,RELATED_TABLE) == table[..] && path.len == 0);
}

fn test_shift_and_copy_discard_calculation_order_by_relationship() {
    for i in 2 {
        var book = opc::Book { .. };
        related_grid(book);
        var id: u8[>..] = [];
        var position = 0;
        let xml = str("<calcChain xmlns=\"",markup::XL_NS,"\"><c r=\"A1\" i=\"1\"/></calcChain>");
        let key = "xl/other-chain.xml";
        assert(ooxml::add_owned_part(book,"xl/workbook.xml",key,"calcChain",
            "spreadsheetml.calcChain",xml[..],false,id,position) == "");
        if i == 0 { assert(xlsx_ops::shift_rows(book,"Sheet1",2,1)); }
        else { assert(xlsx_ops::copy_sheet(book,"/Sheet1","New")); }
        assert(opc::index(book,key) < 0);
        assert(find(opc::read(book,"xl/_rels/workbook.xml.rels"),"calcChain") < 0);
        assert(find(opc::read(book,"[Content_Types].xml"),key) < 0);
    }
}
