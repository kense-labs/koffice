import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_worksheet_attachment_membership_and_query_order() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="2"><c r="B2"><v>5</v></c><c><v>7</v></c></row>
          <row><c r="B3"><v>9</v></c></row></sheetData>
        </worksheet>
    """));
    var edit = ooxml::CommentEdit { .. };
    edit.author.append("李");
    edit.text.append("检查");
    var path: u8[>..] = [];
    assert(ooxml::edit_comment(book,"add","/Sheet1/D1",edit,path).len == 0);
    path.clear();
    assert(ooxml::edit_comment(book,"add","/Sheet1/C2",edit,path).len == 0);
    var attached: u8[>..] = [];
    var orphan: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/C2/comment",0,attached));
    assert(ooxml::get_node_json(book,"/Sheet1/D1/comment",0,orphan));
    assert(ooxml::get_node_json(book,"/Sheet1",0,node));
    assert(find(node[..],"\"childCount\":3") >= 0 && find(node[..],"\"children\"") < 0);
    assert(ooxml::get_node_json(book,"/Sheet1",1,node));
    assert(find(node[..],orphan[..]) >= 0 && find(node[..],attached[..]) < 0);
    assert(ooxml::get_node_json(book,"/Sheet1",3,node));
    assert(find(node[..],attached[..]) >= 0 && find(node[..],orphan[..]) > find(node[..],attached[..]));
    var total = 0;
    assert(ooxml::query_json(book,"comment",1,node,total) && total == 2 && node[..] == attached[..]);
    assert(ooxml::query_json(book,"sheet > comment",5,node,total) && total == 1 && node[..] == orphan[..]);
    assert(ooxml::query_json(book,"Sheet1!row[2] > cell > comment[author=李]",5,node,total));
    assert(total == 1 && node[..] == attached[..]);
    assert(ooxml::query_json(book,"row > cell, cell[column=B]",2,node,total) && total == 3);
    assert(find(node[..],"/Sheet1/C2") > find(node[..],"/Sheet1/B2") && find(node[..],"/Sheet1/B3") < 0);
}

fn test_query_sparse_rows_parent_filters_and_virtual_columns() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetViews><sheetView workbookViewId="0">
            <pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>
          </sheetView></sheetViews>
          <sheetData><row r="4"><c r="B4"><v>5</v></c></row><row r="9"><c r="B9"><v>29</v></c></row></sheetData>
        </worksheet>
    """));
    var out: u8[>..] = [];
    var node: u8[>..] = [];
    var total = 0;
    assert(ooxml::get_node_json(book,"/Sheet1/col[2]",1,node));
    assert(ooxml::get_node_json(book,"/Sheet1/col[b]",1,out) && node[..] == out[..]);
    assert(find(node[..],"/Sheet1/col[B]") > 0 && find(node[..],"5\\n29") > 0);
    assert(!ooxml::get_node_json(book,"/Sheet1/col[XFE]",0,out));
    assert(ooxml::get_node_json(book,"/Sheet1/B9",0,node));
    assert(ooxml::query_json(book,"workbook > sheet[sheetId=1] > row[9] > B",4,out,total));
    assert(total == 1 && out[..] == node[..]);
    assert(ooxml::query_json(book,"/Sheet1/cell[value>10]",4,out,total) && total == 1 && out[..] == node[..]);
    assert(ooxml::query_json(book,"worksheet > freeze",4,out,total));
    assert(ooxml::get_node_json(book,"/Sheet1/freeze",0,node) && total == 1 && out[..] == node[..]);
    assert(ooxml::query_json(book,"cell[1]",4,out,total) && total == 0);
    assert(ooxml::query_json(book,"sheet > cell",4,out,total) && total == 0);
}
