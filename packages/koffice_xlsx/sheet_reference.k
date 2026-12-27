namespace xlsx_ops;
import std;
import koffice_formula;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .tables_refs;
import .tables_formula;

fn skip_table_selector(src: const u8[:], cursor: formula::Syntax&) -> bool {
    // Column names can contain strings resembling sheet names. Skip the
    // entire nested selector and honor Excel's apostrophe escapes.
    var depth = 0;
    while cursor.pos < src.len {
        let c = src[cursor.pos];
        cursor.pos++;
        if c == '\'' { cursor.pos++; continue; }
        if c == '[' { depth++; }
        if c == ']' {
            depth--;
            if depth == 0 { break; }
        }
    }
    return depth == 0;
}

// Structural edits and worksheet copies invalidate the calculation order.
// Follow the workbook relationship instead of deleting a conventional path.
fn discard_sheet_chain(book: opc::Book&) -> bool {
    let owner = "xl/workbook.xml";
    let links = opc::read(book,"xl/_rels/workbook.xml.rels");
    var records: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(links,"Relationship",2,records) { return false; }
    var id: u8[>..] = [];
    var path: u8[>..] = [];
    for item in records {
        let attrs = ooxml::validation_attrs(links[item.start..item.end]);
        let uri = xml_dom::get_attr(attrs,"Type");
        if !ends_with(uri[..],"/calcChain") { continue; }
        if id.len > 0 || xml_dom::get_attr(attrs,"TargetMode","Internal")[..] != "Internal" { return false; }
        id.append(xml_dom::get_attr(attrs,"Id")[..]);
        path.append(ooxml::table_rel_target(owner,xml_dom::get_attr(attrs,"Target")[..])[..]);
        if id.len == 0 || path.len == 0 { return false; }
    }
    if id.len == 0 { return true; }
    var root: u8[>..] = [];
    var ns: u8[>..] = [];
    if !xml_dom::root_info(opc::read(book,path[..]),root,ns) || root[..] != "calcChain" ||
       (ns[..] != markup::XL_NS && ns[..] != "http://purl.oclc.org/ooxml/spreadsheetml/main") ||
       opc::index(book,ooxml::table_rel_part(path[..])[..]) >= 0 { return false; }
    return ooxml::annotation_unlink(book,owner,id[..],path[..]) && opc::index(book,path[..]) < 0;
}

// A hyperlink location may also be a named destination or free text.
// Only a complete cell/range or a qualified local name denotes a sheet target.
fn sheet_link_address(raw: const u8[:], sheet: const u8[:], local: bool, allow_name: bool) -> i64 {
    if raw.len == 0 { return -1; }
    var cursor = formula::Syntax { .. };
    var qualifier: u8[>..] = [];
    if !table_qualifier(raw,cursor,qualifier) { return -1; }
    if qualifier.len == 0 {
        if !local || cursor.pos != 0 { return -1; }
    } else if !ooxml::sheet_equal(qualifier[..],sheet) { return -1; }
    let address = raw[cursor.pos..];
    if allow_name && ooxml::valid_defined_name(address) { return cursor.pos; }
    let colon = find(address,":");
    let first = if colon < 0 { address } else { address[..colon] };
    let _,_,valid = formula::parse_a1(first);
    if !valid { return -1; }
    if colon >= 0 {
        let _,_,ok = formula::parse_a1(address[colon+1..]);
        if !ok { return -1; }
    }
    return cursor.pos;
}

fn sheet_formula_part(key: const u8[:]) -> i64 {
    if !ends_with(key,".xml") { return 0; }
    if key == "xl/workbook.xml" { return TABLE_BOOK_PART; }
    if starts_with(key,"xl/worksheets/") { return TABLE_SHEET_PART; }
    if starts_with(key,"xl/tables/") { return TABLE_LIST_PART; }
    if starts_with(key,"xl/charts/") { return TABLE_CHART_PART; }
    return 0;
}
