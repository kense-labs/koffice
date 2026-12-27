import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_freeze_round_trip_and_remove() {
    var original = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,original));
    var path: u8[>..] = [];
    assert(xlsx_ops::freeze(original,"/sheet1",2,1,"c5",false,path).len == 0);
    assert(path[..] == "/Sheet1/freeze");
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(original,bytes) && opc::open(bytes[..],reopened));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(reopened,path[..],0,node));
    assert(find(node[..],"bottomRight") > 0 && find(node[..],"C5") > 0);
    path.clear();
    assert(xlsx_ops::freeze(reopened,"/Sheet1",0,1,"B1",false,path).len == 0);
    assert(ooxml::get_node_json(reopened,path[..],0,node) && find(node[..],"topRight") > 0);
    path.clear();
    assert(xlsx_ops::freeze(reopened,"/Sheet1",0,0,"",true,path).len == 0);
    assert(!ooxml::get_node_json(reopened,path[..],0,node));
    assert(xlsx_ops::freeze(reopened,"/Sheet1",0,0,"",true,path) == "use.office.node_not_found");
}

fn test_freeze_targets_one_view_and_keeps_selections() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let part = "xl/worksheets/sheet1.xml";
    let other = """<x:sheetView workbookViewId="1"><x:pane foo="other"/></x:sheetView>""";
    let selection = """<x:selection activeCell="D2" sqref="D2"/>""";
    let source = str("""<x:worksheet xmlns:x="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><x:sheetViews>""",
                     other,"""<x:sheetView workbookViewId="0">""",selection,"</x:sheetView></x:sheetViews><x:sheetData/></x:worksheet>");
    assert(opc::set_part(book,part,source[..]));
    var path: u8[>..] = [];
    assert(xlsx_ops::freeze(book,"/Sheet1",1,0,"A2",false,path).len == 0);
    let edited = opc::read(book,part);
    assert(find(edited,other) > 0 && find(edited,"<x:pane ySplit=") < find(edited,selection));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,path[..],0,node) && find(node[..],"bottomLeft") > 0);
    path.clear();
    assert(xlsx_ops::freeze(book,"/Sheet1",0,0,"",true,path).len == 0);
    assert(opc::read(book,part) == source[..]);
}

fn test_freeze_rejects_invalid_geometry_and_unknown_content_without_changes() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let part = "xl/worksheets/sheet1.xml";
    let xml = """<worksheet><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" extra="keep"/></sheetView></sheetViews><sheetData/></worksheet>""";
    assert(opc::set_part(book,part,xml));
    var path: u8[>..] = [];
    assert(xlsx_ops::freeze(book,"/Sheet1",0,0,"A1",false,path) == "use.office.spreadsheet_freeze_empty");
    assert(xlsx_ops::freeze(book,"/Sheet1",1048576,0,"A1",false,path) == "use.office.spreadsheet_freeze_row_limit");
    assert(xlsx_ops::freeze(book,"/Sheet1",0,16384,"A1",false,path) == "use.office.spreadsheet_freeze_column_limit");
    assert(xlsx_ops::freeze(book,"/Sheet1",1,1,"?",false,path) == "use.office.spreadsheet_freeze_cell_invalid");
    assert(xlsx_ops::freeze(book,"/Sheet1",1,1,"B1",false,path) == "use.office.spreadsheet_freeze_geometry_invalid");
    assert(xlsx_ops::freeze(book,"/Sheet1",1,1,"B2",false,path) == ooxml::FREEZE_UNKNOWN);
    assert(xlsx_ops::freeze(book,"/Sheet1",0,0,"",true,path) == ooxml::FREEZE_UNKNOWN);
    assert(path.len == 0 && opc::read(book,part) == xml);
}
