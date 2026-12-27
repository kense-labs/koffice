import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const LINK_SHEET: const u8[:] = "xl/worksheets/sheet1.xml";
const LINK_RELS: const u8[:] = "xl/worksheets/_rels/sheet1.xml.rels";

fn link_book(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
}

fn test_hyperlink_existing_sheet_readback_depth_and_query() {
    var book = opc::Book { .. };
    link_book(book);
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\" xmlns:h=\"",opc::R,"\">",
        "<sheetData><row r=\"2\"><c r=\"A2\" t=\"inlineStr\"><is><t>Amount</t></is></c></row></sheetData>",
        "<hyperlinks><hyperlink ref=\"D2:C1\" location=\"Sheet1!D1\" display=\"Data\"/>",
        "<hyperlink ref=\"A2\" h:id=\"link5\" tooltip=\"Price\"/><hyperlink ref=\"B3\" location=\"Sheet1!A2\"/>",
        "</hyperlinks></worksheet>");
    let rel = "<Relationship Id=\"link5\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"https://example.org\" TargetMode=\"External\"/>";
    assert(opc::set_part(book,LINK_SHEET,src[..]) && opc::set_part(book,LINK_RELS,opc::relations(rel[..])[..]));
    var node: u8[>..] = [];
    var out: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/A2/hyperlink",0,node));
    assert(find(node[..],"\"target\":\"https://example.org\"") >= 0 && find(node[..],"\"text\":\"Amount\"") >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/A2",0,out) && find(out[..],"\"childCount\":1") >= 0 && find(out[..],"children") < 0);
    assert(ooxml::get_node_json(book,"/Sheet1",3,out) && find(out[..],node[..]) >= 0 && find(out[..],"/Sheet1/hyperlink[2]") >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/hyperlink[1]",0,out) && find(out[..],"\"ref\":\"C1:D2\"") >= 0);
    var count = 0;
    assert(ooxml::query_json(book,"hyperlink",1,out,count) && count == 3 && out[..] == node[..]);
    assert(ooxml::query_json(book,"hyperlink[targetKind=external][tooltip]",5,out,count) && count == 1 && out[..] == node[..]);
    assert(ooxml::query_json(book,"hyperlink[1]",5,out,count) && count == 1 && find(out[..],"C1:D2") >= 0);
    assert(ooxml::query_json(book,"cell > hyperlink:contains(amount)",5,out,count) && count == 1 && out[..] == node[..]);
    assert(ooxml::query_json(book,"sheet > hyperlink",5,out,count) && count == 2);
}

fn test_hyperlink_add_update_remove_and_relationship_cleanup() {
    var book = opc::Book { .. };
    link_book(book);
    var path: u8[>..] = [];
    var link = ooxml::Hyperlink { has_display: true, has_tooltip: true, .. };
    link.target.append("https://example.org/?a=1&b=2");
    link.display.append("A & B");
    link.tooltip.append("Details");
    assert(xlsx_ops::write_hyperlink(book,"/sheet1/a1",link,false,path) == "");
    assert(path[..] == "/Sheet1/A1/hyperlink");
    assert(find(opc::read(book,LINK_SHEET),"<t>A &amp; B</t>") >= 0);
    assert(find(opc::read(book,LINK_RELS),"Target=\"https://example.org/?a=1&amp;b=2\"") >= 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,path[..],0,node) && find(node[..],"\"tooltip\":\"Details\"") >= 0);
    var replacement = ooxml::Hyperlink { external: false, .. };
    replacement.target.append("Sheet1!B3");
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/A1/hyperlink",replacement,false,path) == "");
    assert(find(opc::read(book,LINK_SHEET),"<t>A &amp; B</t>") >= 0 && find(opc::read(book,LINK_RELS),"rId1") < 0);
    assert(ooxml::get_node_json(book,path[..],0,node));
    assert(find(node[..],"\"targetKind\":\"internal\"") >= 0 && find(node[..],"\"tooltip\"") < 0);
    assert(find(node[..],"\"text\":\"A & B\"") >= 0 && find(node[..],"\"display\"") < 0);
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/A1/hyperlink",link,true,path) == "");
    assert(find(opc::read(book,LINK_SHEET),"hyperlinks") < 0 && !ooxml::get_node_json(book,path[..],0,node));
    assert(ooxml::get_node_json(book,"/Sheet1/A1",0,node) && find(node[..],"A & B") >= 0);
}

fn test_hyperlink_ranges_and_shared_targets() {
    var book = opc::Book { .. };
    link_book(book);
    var path: u8[>..] = [];
    var link = ooxml::Hyperlink { .. };
    link.target.append("https://example.org");
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/C4:B2",link,false,path) == "");
    assert(path[..] == "/Sheet1/hyperlink[1]" && find(opc::read(book,LINK_SHEET),"ref=\"B2:C4\"") >= 0);
    let before = book.buffer.len;
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/C3",link,false,path) == "use.office.hyperlink_range_conflict");
    assert(book.buffer.len == before && find(opc::read(book,LINK_SHEET),"<row") < 0);
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/hyperlink[1]",link,false,path) == "");
    assert(find(opc::read(book,LINK_RELS),"rId2") < 0);
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/D5:E6",link,false,path) == "");
    assert(path[..] == "/Sheet1/hyperlink[2]" && find(opc::read(book,LINK_RELS),"rId2") >= 0);
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/hyperlink[1]",link,true,path) == "");
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],reopened));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(reopened,"/Sheet1/hyperlink[1]",0,node) && find(node[..],"D5:E6") >= 0);
    assert(find(opc::read(reopened,LINK_RELS),"rId1") < 0 && find(opc::read(reopened,LINK_RELS),"rId2") >= 0);
}

fn test_hyperlink_preserve_prefix_extensions_and_shared_relationship() {
    var book = opc::Book { .. };
    link_book(book);
    let src = str("<m:worksheet xmlns:m=\"",markup::XL_NS,"\" xmlns:r=\"urn:vendor\" xmlns:h=\"",opc::R,"\">",
        "<m:sheetData><m:row r=\"1\"><m:c r=\"A1\"><m:f>1+1</m:f><m:v>2</m:v></m:c></m:row></m:sheetData>",
        "<m:hyperlinks><m:hyperlink ref=\"A1\" h:id=\"rId1\" r:id=\"rId1\" r:keep=\"meta\"><r:future/></m:hyperlink>",
        "<m:hyperlink ref=\"B1:C2\" h:id=\"rId1\"/></m:hyperlinks><m:extLst/></m:worksheet>");
    let rel = str("<Relationship Id=\"rId1\" Type=\"",opc::R,"/hyperlink\" Target=\"https://example.org\" TargetMode=\"External\"/>");
    assert(opc::set_part(book,LINK_SHEET,src[..]) && opc::set_part(book,LINK_RELS,opc::relations(rel[..])[..]));
    var path: u8[>..] = [];
    var link = ooxml::Hyperlink { .. };
    link.target.append("https://example.org/new");
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/A1",link,false,path) == "");
    let sheet = opc::read(book,LINK_SHEET);
    assert(find(sheet,"<m:f>1+1</m:f><m:v>2</m:v>") >= 0 && find(sheet,"<r:future/>") >= 0);
    assert(find(sheet,"r:id=\"rId1\"") >= 0 && find(sheet,"r:keep=\"meta\"") >= 0 && find(sheet,"h:id=\"rId2\"") >= 0);
    let rels = opc::read(book,LINK_RELS);
    assert(find(rels,"rId1") >= 0 && find(rels,"rId2") >= 0);
    let before = book.buffer.len;
    link.target.clear();
    link.target.append("javascript:alert(1)");
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/D1",link,false,path) == ooxml::HYPERLINK_URI_INVALID);
    assert(book.buffer.len == before);
}

fn test_hyperlink_implicit_coordinates_preserve_existing_cell() {
    var book = opc::Book { .. };
    link_book(book);
    let data = "<sheetData><row r=\"3\"><c r=\"D3\"><v>1</v></c><c><v>2</v></c></row><row><c><v>3</v></c></row></sheetData>";
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\">",data,
        "<hyperlinks><hyperlink ref=\"E3\" location=\"Sheet1!A4\"/></hyperlinks></worksheet>");
    assert(opc::set_part(book,LINK_SHEET,src[..]));
    var out: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/E3/hyperlink",0,out) && find(out[..],"\"text\":\"2\"") >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/E3",1,out) && find(out[..],"/Sheet1/E3/hyperlink") >= 0);
    var link = ooxml::Hyperlink { .. };
    link.target.append("https://example.org/data");
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/A4",link,false,out) == "" && out[..] == "/Sheet1/A4/hyperlink");
    assert(find(opc::read(book,LINK_SHEET),data) >= 0);
    var count = 0;
    assert(ooxml::query_json(book,"hyperlink",20,out,count) && count == 2 && find(out[..],"\"text\":\"3\"") >= 0);
    assert(xlsx_ops::write_hyperlink(book,"/Sheet1/E3/hyperlink",link,true,out) == "");
    assert(find(opc::read(book,LINK_SHEET),data) >= 0);
}
