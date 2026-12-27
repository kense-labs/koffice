// Preserve the distinction between an inspectable table and one whose
// columns, style and embedded filter can safely be rewritten.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .tables;
import .tables_parts;
import .validation;

fn table_attrs_supported(attrs: const u8[:], allowed: const u8[:], extensions: bool = false) -> bool {
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        if extensions && (key[..] == "xmlns" || contains(key[..],':')) { continue; }
        if find(allowed,str(" ",key[..]," ")[..]) < 0 { return false; }
    }
    return true;
}

fn table_unsigned(attrs: const u8[:], key: const u8[:], fallback: i64) -> i64 {
    let value = xml_dom::get_attr(attrs,key,str(fallback)[..]);
    let n,ok = parse_int(value[..]);
    return if ok && n >= 0 && named_digits(value[..]) { n } else { -1 };
}

fn read_table_attrs(attrs: const u8[:], table: Table&) -> bool {
    table.id = table_unsigned(attrs,"id",0);
    table.name.append(xml_dom::get_attr(attrs,"name")[..]);
    table.display_name.append(xml_dom::get_attr(attrs,"displayName",table.name[..])[..]);
    if table.name.len == 0 || table.id < 1 || table.id > 4294967295 ||
       !parse_rect(xml_dom::get_attr(attrs,"ref")[..],table.rect) { return false; }
    table.refs.append(rect_ref(table.rect)[..]);
    let header = table_unsigned(attrs,"headerRowCount",1);
    let totals = table_unsigned(attrs,"totalsRowCount",0);
    var shown = false;
    if header < 0 || totals < 0 || !validation_bool(xml_dom::get_attr(attrs,"totalsRowShown",str(totals > 0)[..])[..],shown) {
        return false;
    }
    table.header_row = header != 0;
    table.totals_row = totals != 0 || shown;
    table.mutable = header <= 1 && totals <= 1 && shown == (totals == 1) &&
        xml_dom::get_attr(attrs,"tableType","worksheet")[..] == "worksheet" &&
        table_attrs_supported(attrs," id name displayName ref headerRowCount totalsRowCount totalsRowShown tableType ",true);
    return true;
}

fn read_table_style(attrs: const u8[:], table: Table&) -> bool {
    table.style.append(xml_dom::get_attr(attrs,"name")[..]);
    if table.style.len == 0 || table_style_family(table.style[..]).len == 0 { table.mutable = false; }
    return validation_bool(xml_dom::get_attr(attrs,"showFirstColumn","0")[..],table.show_first_column) &&
           validation_bool(xml_dom::get_attr(attrs,"showLastColumn","0")[..],table.show_last_column) &&
           validation_bool(xml_dom::get_attr(attrs,"showRowStripes","0")[..],table.show_row_stripes) &&
           validation_bool(xml_dom::get_attr(attrs,"showColumnStripes","0")[..],table.show_column_stripes);
}

fn read_table(src: const u8[:], table: Table&, filter: AutoFilter&) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var ns: u8[>..] = [];
    var columns = false;
    var style = false;
    var expected = 0;
    table.style.clear();
    table.show_row_stripes = false;
    loop {
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind == xml::TOK_END_ELEM { continue; }
        let element = tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE;
        let depth = nest.names.len - (if tok.kind == xml::TOK_START_ELEM { 1 } else { 0 });
        if !element && depth < 2 { continue; }
        let key = if element { xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]) } else { "" };
        let attrs = src[tok.data_start..tok.data_start+tok.data_len];
        if depth == 0 {
            ns.append(validation_namespace(src,tok)[..]);
            if key != "table" || (ns[..] != markup::XL_NS && ns[..] != "http://purl.oclc.org/ooxml/spreadsheetml/main") ||
               !read_table_attrs(attrs,table) { return false; }
            continue;
        }
        let root = nest.names[0];
        let inherited = src[root.data_start..root.data_start+root.data_len];
        if depth == 1 {
            if validation_namespace(src,tok,inherited)[..] != ns[..] { continue; }
            if key == "tableColumns" {
                if columns { return false; }
                columns = true;
                expected = table.rect.right-table.rect.left+1;
                if table_unsigned(attrs,"count",expected) != expected { return false; }
                if !table_attrs_supported(attrs," count ") { table.unknown = true; }
            } else if key == "tableStyleInfo" {
                if style || !read_table_style(attrs,table) { return false; }
                style = true;
            } else if key != "autoFilter" && key != "extLst" { table.mutable = false; }
            continue;
        }
        let group = nest.names[1];
        let parent = xml_dom::local_name(src[group.name_start..group.name_start+group.name_len]);
        if parent != "tableColumns" { continue; }
        if tok.kind == xml::TOK_TEXT && trim(attrs).len == 0 { continue; }
        // Group metadata and comments do not affect typed readback, but a
        // whole-column rewrite would drop them. Record that separately.
        if !element { table.unknown = true; continue; }
        if depth > 2 { table.mutable = false; continue; }
        if key != "tableColumn" ||
           validation_namespace(src,tok,inherited,src[group.data_start..group.data_start+group.data_len])[..] != ns[..] {
            table.unknown = true;
            continue;
        }
        let name = xml_dom::get_attr(attrs,"name");
        if name.len == 0 || table.columns.len >= expected { return false; }
        if !filter_attrs(attrs,"id name") { table.mutable = false; }
        else if !table_attrs_supported(attrs," id name ") { table.unknown = true; }
        append_table_column(table,name[..],xml_dom::get_attr(attrs,"id")[..]);
    }
    if !columns || table.columns.len != expected || !read_filter(src,filter) { return false; }
    if filter.unknown { table.unknown = true; }
    if filter.refs.len == 0 { table.mutable = table.mutable && !table.header_row; }
    else {
        var actual = CellRect { .. };
        table.mutable = table.mutable && table.header_row && filter.mutable &&
            parse_rect(filter.refs[..],actual) && same_rect(actual,table_filter_rect(table));
    }
    return true;
}

fn sheet_table(book: const opc::Book&, sheet_part: const u8[:], index: i64, table: Table&, filter: AutoFilter&) -> bool {
    var parts = TableParts { .. };
    return read_table_parts(book,sheet_part,parts) && index > 0 && index <= parts.items.len &&
           read_table(opc::read(book,table_part(parts,index-1)),table,filter);
}
