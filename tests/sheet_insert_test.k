import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_insert_new_worksheet_appends_a_blank_visible_tab() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(data) && opc::open(data[..],book));
    let original = str(opc::read(book,"xl/worksheets/sheet1.xml"));
    var name: u8[>..] = [];
    for i in 31 { name.append("表"); }
    assert(xlsx_ops::add_sheet(book,name[..]) == "");
    name.append("表");
    assert(xlsx_ops::add_sheet(book,name[..]) == "use.office.spreadsheet_sheet_name_invalid");
    assert(xlsx_ops::add_sheet(book,"Summary & Totals") == "");
    var part: u8[>..] = [];
    assert(xlsx_ops::find_sheet_part(book,"/summary & totals",part) == 2);
    assert(find(opc::read(book,part[..]),"<sheetData/>") > 0);
    assert(find(opc::read(book,part[..]),"<dimension ref=\"A1\"/>") > 0);
    assert(opc::read(book,"xl/worksheets/sheet1.xml") == original[..]);
    var exported: u8[>..] = [];
    assert(opc::save_book(book,exported));
    var reopened = opc::Book { .. };
    assert(opc::open(exported[..],reopened));
    var node: u8[>..] = [];
    assert(xlsx_ops::set_boolean(reopened,"/Summary & Totals/C4",true,node) == "");
    assert(opc::read(reopened,"xl/worksheets/sheet1.xml") == original[..]);
}

fn test_insert_refuses_duplicate_and_invalid_names_without_mutation() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(data) && opc::open(data[..],book));
    let before = str(opc::read(book,"xl/workbook.xml"));
    let n = book.parts.len;
    let code = "use.office.spreadsheet_sheet_name_invalid";
    assert(xlsx_ops::add_sheet(book,"sheet1") == "use.office.spreadsheet_sheet_exists");
    assert(xlsx_ops::add_sheet(book,"name'") == code);
    assert(xlsx_ops::add_sheet(book,"'edge") == code);
    assert(xlsx_ops::add_sheet(book,"ctrl\x7f") == code);
    assert(xlsx_ops::add_sheet(book,"bad/name") == code);
    assert(xlsx_ops::add_sheet(book,"") == code);
    assert(book.parts.len == n && before[..] == opc::read(book,"xl/workbook.xml"));
}
