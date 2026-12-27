// Semantic table paths are relative to the worksheet and independent of the
// workbook-wide table ID or the URI chosen for its part.
namespace ooxml;
import std;
import koffice_opc;
import koffice_formula;
import .tables_read;

const TABLE_FIELDS: const u8[:][14] = [
    "id","name","displayName","ref","headerRow","totalsRow","showFirstColumn","showLastColumn",
    "showRowStripes","showColumnStripes","nativeMutable","styleName","styleFamily","styleNumber",
];

fn table_field(table: const Table&, key: const u8[:], out: u8[>..]&) {
    out.clear();
    if key == "id" { format(out,table.id); }
    else if key == "name" { out.append(table.name[..]); }
    else if key == "displayName" { out.append(table.display_name[..]); }
    else if key == "ref" { out.append(table.refs[..]); }
    else if key == "headerRow" { format(out,table.header_row); }
    else if key == "totalsRow" { format(out,table.totals_row); }
    else if key == "showFirstColumn" { format(out,table.show_first_column); }
    else if key == "showLastColumn" { format(out,table.show_last_column); }
    else if key == "showRowStripes" { format(out,table.show_row_stripes); }
    else if key == "showColumnStripes" { format(out,table.show_column_stripes); }
    else if key == "nativeMutable" { format(out,table.mutable); }
    else {
        let family = table_style_family(table.style[..]);
        if key == "styleFamily" { out.append(family); }
        if key == "styleName" && family.len == 0 { out.append(table.style[..]); }
        if key == "styleNumber" && family.len > 0 && family != "none" {
            let n,_ = parse_int(table.style[10+family.len..]);
            format(out,n);
        }
    }
}

fn table_column_node(table: const Table&, path: const u8[:], i: i64, out: u8[>..]&) {
    let column = table.columns[i];
    let name = table_column(table,i);
    var fields: u8[>..] = [];
    format_property(fields,"name",name);
    format_property(fields,"id",table.pool[column.id_start..column.end]);
    fields.push('}');
    append_node_json(out,str(path,"/column[",i+1,"]"),"column","table-column",name,0,"",fields[..]);
}

fn sheet_table_node(table: const Table&, filter: const AutoFilter&, path: const u8[:], depth: i64, out: u8[>..]&) {
    var fields: u8[>..] = [];
    var value: u8[>..] = [];
    for key in TABLE_FIELDS {
        table_field(table,key,value);
        format_property(fields,key,value[..]);
    }
    fields.push('}');
    let has_filter = filter.refs.len > 0;
    var children: u8[>..] = [];
    if depth > 0 {
        for i in table.columns.len {
            if i > 0 { children.push(','); }
            table_column_node(table,path,i,children);
        }
        if has_filter {
            if children.len > 0 { children.push(','); }
            filter_node(filter,str(path,"/autofilter")[..],depth-1,children);
        }
    }
    let count = table.columns.len + (if has_filter { 1 } else { 0 });
    append_node_json(out,path,"table","table",table.name[..],count,children[..],fields[..]);
}

fn get_sheet_table(book: const opc::Book&, part: const u8[:], sheet: const u8[:], segment: const u8[:],
                   depth: i64, out: u8[>..]&) -> bool {
    let slash = find(segment,"/");
    let index = table_index(if slash < 0 { segment } else { segment[..slash] });
    var table = Table { .. };
    var filter = AutoFilter { .. };
    if !sheet_table(book,part,index,table,filter) { return false; }
    let path = str("/",sheet,"/table[",index,"]");
    if slash < 0 {
        sheet_table_node(table,filter,path[..],depth,out);
        return true;
    }
    let child = segment[slash+1..];
    let lower = formula::lower_ascii(child);
    let col = parse_one_based_index(lower[..],"column[");
    if col > 0 && col <= table.columns.len && lower[..] == str("column[",col,"]")[..] {
        table_column_node(table,path[..],col-1,out);
        return true;
    }
    if filter.refs.len == 0 || !(lower[..] == "autofilter" || starts_with(lower[..],"autofilter/")) { return false; }
    let nested = if child.len > 10 { child[11..] } else { "" };
    return get_filter_node(filter,str(path[..],"/autofilter")[..],nested,depth,out);
}

fn table_matches(table: const Table&, path: const u8[:], index: i64, filters: const u8[:]) -> bool {
    var cursor = 0;
    var key: u8[>..] = [];
    var expected: u8[>..] = [];
    var presence = false;
    var actual: u8[>..] = [];
    while cursor < filters.len {
        if !next_sheet_filter(filters,cursor,key,expected,presence) { return false; }
        actual.clear();
        if presence && named_digits(key[..]) {
            if key[..] != str(index)[..] { return false; }
            continue;
        }
        if sheet_equal(key[..],"text") || sheet_equal(key[..],"value") { actual.append(table.name[..]); }
        else if sheet_equal(key[..],"type") { actual.append("table"); }
        else if sheet_equal(key[..],"path") { actual.append(path); }
        else {
            for field in TABLE_FIELDS {
                if sheet_equal(field,key[..]) { table_field(table,field,actual); break; }
            }
        }
        if actual.len == 0 || (presence && actual[..] == "false") || (!presence && !sheet_equal(actual[..],expected[..])) { return false; }
    }
    return true;
}

fn table_selector(selector: const u8[:]) -> const u8[:], const u8[:] {
    let tag = named_base(selector);
    let bang = find(tag,"!");
    if bang > 0 { return trim(selector[..bang]),trim(selector[bang+1..]); }
    if starts_with(tag,"/") {
        let slash = find(tag[1..],"/")+1;
        if slash > 1 { return tag[1..slash],selector[slash+1..]; }
    }
    let gt = find(tag,">");
    if gt > 0 && sheet_equal(trim(tag[..gt]),"sheet") { return "",trim(selector[gt+1..]); }
    return "",selector;
}

fn table_query(selector: const u8[:]) -> bool {
    let base = named_base(selector);
    return sheet_equal(base,"table") || sheet_equal(base,"tbl");
}

fn query_table_nodes(book: const opc::Book&, part: const u8[:], sheet: const u8[:], selector: const u8[:],
                     limit: i64, out: u8[>..]&, total: i64&) -> bool {
    var parts = TableParts { .. };
    if !read_table_parts(book,part,parts) { return false; }
    let tables = table_query(selector);
    let filters = selector[named_base(selector).len..];
    for i in parts.items.len {
        var table = Table { .. };
        var filter = AutoFilter { .. };
        if !read_table(opc::read(book,table_part(parts,i)),table,filter) { return false; }
        let path = str("/",sheet,"/table[",i+1,"]");
        if !tables {
            if filter.refs.len > 0 &&
               !query_filter_nodes(filter,str(path[..],"/autofilter")[..],selector,limit,out,total) { return false; }
            continue;
        }
        if !table_matches(table,path[..],i+1,filters) { continue; }
        total++;
        if total > limit { continue; }
        if out.len > 0 { out.push(','); }
        sheet_table_node(table,filter,path[..],0,out);
    }
    return true;
}
