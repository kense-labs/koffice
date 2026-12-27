import std;
import koffice_opc;
import koffice_docx;

fn table_fixture_xml(attributes: const u8[:] = "", style: const u8[:] = "TableStyleLight21",
                     columns: const u8[:] = "", filter_ref: const u8[:] = "B2:C4") -> u8[>..] {
    return str(opc::XML,"<m:table xmlns:m=\"",markup::XL_NS,"\" xmlns:v=\"urn:vendor\" name=\"Sales\" displayName=\"Inventory\"",
        " id=\"27\" ref=\"B2:C5\" totalsRowCount=\"1\" v:revision=\"42\" ",attributes,">",
        "<m:autoFilter ref=\"",filter_ref,"\"><m:filterColumn colId=\"1\"><m:filters><m:filter val=\"Red\"/></m:filters></m:filterColumn></m:autoFilter>",
        "<m:tableColumns count=\"2\"><m:tableColumn id=\"7\" name=\"Items &amp; Qty\"/>",
        "<m:tableColumn id=\"9\" name=\"Colour\">",columns,"</m:tableColumn></m:tableColumns>",
        "<m:tableStyleInfo name=\"",style,"\" showLastColumn=\"1\" v:stamp=\"keep\"/><m:extLst><v:keep/></m:extLst></m:table>");
}

fn table_fixture(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let sheet = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData/><tableParts count=\"1\" xmlns:link=\"",opc::R,
                    "\"><tablePart link:id=\"tbl3\"/></tableParts></worksheet>");
    let rels = str("<Relationships xmlns=\"",opc::REL,"\"><Relationship Id=\"tbl3\" Type=\"",opc::R,
                   "/table\" Target=\"../tables/table8.xml\"/></Relationships>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",sheet[..]));
    assert(opc::set_part(book,"xl/worksheets/_rels/sheet1.xml.rels",rels[..]));
    assert(opc::set_part(book,"xl/tables/table8.xml",table_fixture_xml()[..]));
}

fn test_table_reads_relationship_identity_and_nested_nodes() {
    var book = opc::Book { .. };
    table_fixture(book);
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(ooxml::sheet_table(book,"xl/worksheets/sheet1.xml",1,table,filter));
    assert(table.mutable && table.id == 27 && table.name[..] == "Sales" && table.display_name[..] == "Inventory");
    assert(table.totals_row && table.header_row && table.show_last_column && !table.show_row_stripes);
    assert(table.columns.len == 2 && ooxml::table_column(table,0) == "Items & Qty");
    assert(filter.refs[..] == "B2:C4" && filter.columns.len == 1);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/Table[1]",1,node));
    assert(find(node[..],"\"childCount\":3") >= 0 && find(node[..],"\"styleNumber\":\"21\"") >= 0);
    assert(find(node[..],"/Sheet1/table[1]/autofilter") >= 0 && find(node[..],"/filterColumn[") < 0);
    assert(ooxml::get_node_json(book,"/Sheet1/table[1]/column[2]",0,node));
    assert(find(node[..],"\"id\":\"9\"") >= 0 && find(node[..],"\"text\":\"Colour\"") >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/table[1]/autofilter/filterColumn[2]/filterValue[1]",0,node));
    assert(find(node[..],"\"text\":\"Red\"") >= 0);
    assert(!ooxml::get_node_json(book,"/Sheet1/table[01]",1,node));
    assert(!ooxml::get_node_json(book,"/Sheet1/table[1]/column[3]",0,node));
    assert(ooxml::get_node_json(book,"/Sheet1",0,node));
    assert(find(node[..],"\"tableCount\":\"1\"") >= 0);
}

fn test_table_query_respects_native_format_and_limit() {
    var book = opc::Book { .. };
    table_fixture(book);
    var out: u8[>..] = [];
    var total = 0;
    assert(ooxml::query_json(book,"table[name=sales][styleFamily=light][totalsRow=true]",1,out,total));
    assert(total == 1 && find(out[..],"\"nativeMutable\":\"true\"") >= 0 && find(out[..],"\"children\"") < 0);
    assert(!ooxml::query_json(book,"tbl[displayName=Inventory]",0,out,total));
    assert(ooxml::query_json(book,"tbl[displayName=Inventory]",1,out,total) && total == 1);
    assert(ooxml::query_json(book,"table > autofilter",1,out,total) && total == 1);
    assert(find(out[..],"/Sheet1/table[1]/autofilter") >= 0);
    assert(ooxml::query_json(book,"filterValue",1,out,total) && total == 1);
    assert(find(out[..],"/filterValue[1]") >= 0);
    assert(ooxml::query_json(book,"Sheet1!table[totalsRow]",2,out,total) && total == 1);
    assert(ooxml::query_json(book,"/Other/table",2,out,total) && total == 0);
    assert(ooxml::query_json(book,"/Sheet1/table[showRowStripes]",2,out,total) && total == 0);
    assert(ooxml::query_json(book,"table[2]",2,out,total) && total == 0);
    assert(ooxml::query_json(book,"sheet > table[ref=B2:C5]",2,out,total) && total == 1);
}

fn test_table_unsupported_xml_is_read_only() {
    let cases: const u8[:][3] = ["<m:calculatedColumnFormula>1</m:calculatedColumnFormula>","<v:extension/>","<m:extLst/>"];
    for content in cases {
        var table = ooxml::Table { .. };
        var filter = ooxml::AutoFilter { .. };
        assert(ooxml::read_table(table_fixture_xml("","TableStyleDark1",content)[..],table,filter));
        assert(!table.mutable && table.name[..] == "Sales");
    }
    var commented = ooxml::Table { .. };
    var with_comment = ooxml::AutoFilter { .. };
    assert(ooxml::read_table(table_fixture_xml("","TableStyleDark1","<!--unowned-->")[..],commented,with_comment));
    assert(commented.mutable && commented.unknown);
    var custom = ooxml::Table { .. };
    var embedded = ooxml::AutoFilter { .. };
    assert(ooxml::read_table(table_fixture_xml("","CompanyTheme")[..],custom,embedded));
    assert(!custom.mutable && custom.style[..] == "CompanyTheme");
    var wrong = ooxml::Table { .. };
    var area = ooxml::AutoFilter { .. };
    assert(ooxml::read_table(table_fixture_xml("","TableStyleLight1","","B2:C5")[..],wrong,area));
    assert(!wrong.mutable);
}

fn test_table_config_validates_unicode_and_range() {
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    table.name.append("销售");
    table.refs.append("c4:b1");
    ooxml::append_table_column(table,"Été");
    assert(ooxml::validate_table(table,filter) == "use.office.spreadsheet_table_column_count_invalid");
    assert(table.refs[..] == "B1:C4" && table.display_name[..] == "销售");
    ooxml::append_table_column(table,"été");
    assert(ooxml::validate_table(table,filter) == "use.office.spreadsheet_table_column_duplicate");
    table.columns.clear();
    ooxml::append_table_column(table,"Name");
    ooxml::append_table_column(table,"Qty");
    assert(ooxml::validate_table(table,filter) == "");
    table.style.clear();
    assert(ooxml::validate_table(table,filter) == "use.office.spreadsheet_table_style_flags_invalid");
    table.style.append("TableStyleMedium29");
    assert(ooxml::validate_table(table,filter) == "use.office.spreadsheet_table_style_invalid");
}

fn test_table_rejects_missing_or_external_relationships() {
    var book = opc::Book { .. };
    table_fixture(book);
    let part = "xl/worksheets/sheet1.xml";
    let rels = ooxml::table_rel_part(part);
    assert(ooxml::table_rel_target(part,"/xl/tables/table8.xml")[..] == "xl/tables/table8.xml");
    assert(ooxml::table_rel_target(part,"../../../outside.xml").len == 0);
    let invalid = str("<Relationships xmlns=\"",opc::REL,"\"><Relationship Id=\"tbl3\" Type=\"",opc::R,
                      "/table\" TargetMode=\"External\" Target=\"../tables/table8.xml\"/></Relationships>");
    assert(opc::set_part(book,rels[..],invalid[..]));
    var parts = ooxml::TableParts { .. };
    assert(!ooxml::read_table_parts(book,part,parts));
    assert(opc::delete_part(book,rels[..]));
    assert(!ooxml::read_table_parts(book,part,parts));
}
