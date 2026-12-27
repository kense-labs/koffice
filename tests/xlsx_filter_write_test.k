import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_filter_sheet_edit_and_readback() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var sheet: u8[>..] = [];
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_filter(book,"/sheet1",true,sheet,filter).len == 0 && sheet[..] == "Sheet1");
    filter.refs.append("h8:d2");
    assert(ooxml::append_filter_json("""{"column":4,"criteria":{"type":"dynamic","kind":"month1"}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"values","values":["one","two"]}}""",filter).len == 0);
    assert(xlsx_ops::write_filter(book,sheet[..],"add",filter).len == 0);
    var loaded = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_filter(book,"/Sheet1/auto-filter",false,sheet,loaded).len == 0);
    assert(loaded.refs[..] == "D2:H8" && loaded.columns[0].column == 1 && loaded.columns[1].dynamic[..] == "M1");
    var node: u8[>..] = [];
    var out: u8[>..] = [];
    var total = 0;
    assert(ooxml::get_node_json(book,"/Sheet1/autofilter/filterColumn[2]/filterValue[2]",0,node));
    assert(ooxml::query_json(book,"filterValue[text=two]",5,out,total) && total == 1 && out[..] == node[..]);
    assert(ooxml::query_json(book,"filtercolumn[criteriaType=dynamic]",5,out,total) && total == 1);
    assert(find(out[..],"/Sheet1/autofilter/filterColumn[5]") >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1",3,out) && find(out[..],node[..]) >= 0);
    assert(xlsx_ops::write_filter(book,sheet[..],"add",filter) == "use.office.spreadsheet_filter_exists");
    var clear = ooxml::AutoFilter { .. };
    clear.refs.append("C3:C4");
    assert(xlsx_ops::write_filter(book,sheet[..],"set",clear).len == 0);
    assert(ooxml::query_json(book,"filtercolumn",5,out,total) && total == 0);
    assert(xlsx_ops::write_filter(book,sheet[..],"remove",clear).len == 0);
    assert(!ooxml::get_node_json(book,"/Sheet1/autofilter",0,out));
}

fn test_filter_wildcards_nested_ranges_and_prefixes() {
    var filter = ooxml::AutoFilter { .. };
    filter.refs.append("A1:F8");
    assert(ooxml::append_filter_json("""{"column":0,"criteria":{"type":"contains","value":"a*?~&中"}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"not-between","lower":"3","upper":"7"}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":2,"criteria":{"type":"between","lower":"a","upper":"z"}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":3,"criteria":{"type":"non-blanks"}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":4,"criteria":{"type":"bottom-percent","percent":40}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":5,"criteria":{"type":"greater-than-or-equal","value":"80"}}""",filter).len == 0);
    assert(ooxml::validate_filter(filter).len == 0);
    var xml: u8[>..] = [];
    xml.append("<x:table xmlns:x=\"urn:sheet\">");
    xlsx_ops::filter_xml(filter,"x:",xml);
    xml.append("</x:table>");
    assert(find(xml[..],"<x:customFilter operator=\"equal\" val=\"*a~*~?~~&amp;中*\"/>") >= 0);
    var parsed = ooxml::AutoFilter { .. };
    assert(ooxml::read_filter(xml[..],parsed) && parsed.mutable && parsed.columns.len == 6);
    assert(ooxml::filter_value(parsed,0) == "a*?~&中");
    assert(ooxml::filter_value(parsed,1) == "3" && ooxml::filter_value(parsed,4) == "z");
    for col,i in parsed.columns { assert(col.kind[..] == filter.columns[i].kind[..]); }
    assert(parsed.columns[4].amount == 40);
}

fn test_filter_write_preserves_unknown_xml_and_rejects_overlap() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let part = "xl/worksheets/sheet1.xml";
    let unknown = "<worksheet><sheetData/><autoFilter ref=\"D2:H8\"><!--unowned--></autoFilter></worksheet>";
    assert(opc::set_part(book,part,unknown));
    var filter = ooxml::AutoFilter { .. };
    filter.refs.append("D2:H8");
    assert(xlsx_ops::write_filter(book,"Sheet1","set",filter) == "use.office.spreadsheet_filter_unknown_content");
    assert(xlsx_ops::write_filter(book,"Sheet1","remove",filter) == "use.office.spreadsheet_filter_unknown_content");
    assert(opc::read(book,part) == unknown);
    let merged = "<worksheet><sheetData/><mergeCells><mergeCell ref=\"D2:E2\"/></mergeCells></worksheet>";
    assert(opc::set_part(book,part,merged));
    assert(xlsx_ops::write_filter(book,"Sheet1","add",filter) == "use.office.spreadsheet_filter_merge_overlap");
    assert(opc::read(book,part) == merged);
}
