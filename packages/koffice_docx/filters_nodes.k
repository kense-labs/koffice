namespace ooxml;
import std;
import koffice_formula;
import koffice_opc;

const FILTER_FIELDS: const u8[:] = "ref filterColumnCount nativeMutable";
const COLUMN_FIELDS: const u8[:] = "column criteriaType includeBlanks value lower upper count percent dynamicKind";

fn filter_field(filter: const AutoFilter&, index: i64, key: const u8[:], value: u8[>..]&) -> bool {
    value.clear();
    if index < 0 {
        if sheet_equal(key,"ref") { value.append(filter.refs[..]); }
        else if sheet_equal(key,"filterColumnCount") { format(value,filter.columns.len); }
        else if sheet_equal(key,"nativeMutable") { format(value,filter.mutable); }
        return value.len > 0;
    }
    let col = filter.columns[index];
    let kind = col.kind[..];
    if sheet_equal(key,"column") { format(value,col.column); }
    else if sheet_equal(key,"criteriaType") { value.append(kind); }
    else if sheet_equal(key,"includeBlanks") && kind == "values" { format(value,col.blanks); }
    else if sheet_equal(key,"value") && filter_comparison(kind) { value.append(filter_value(filter,col.first)); }
    else if (kind == "between" || kind == "not-between") && sheet_equal(key,"lower") { value.append(filter_value(filter,col.first)); }
    else if (kind == "between" || kind == "not-between") && sheet_equal(key,"upper") { value.append(filter_value(filter,col.first+1)); }
    else if sheet_equal(key,"count") && (kind == "top" || kind == "bottom") { format(value,col.amount); }
    else if sheet_equal(key,"percent") && (kind == "top-percent" || kind == "bottom-percent") { format(value,col.amount); }
    else if sheet_equal(key,"dynamicKind") && kind == "dynamic" { value.append(col.dynamic[..]); }
    return value.len > 0;
}

fn filter_column_node(filter: const AutoFilter&, index: i64, path: const u8[:], depth: i64, out: u8[>..]&) {
    let col = filter.columns[index];
    let count = if col.kind[..] == "values" { col.count } else { 0 };
    var info: u8[>..] = [];
    var value: u8[>..] = [];
    for field in split(COLUMN_FIELDS,' ') {
        if filter_field(filter,index,field,value) { format_property(info,field,value[..]); }
    }
    info.push('}');
    var children: u8[>..] = [];
    if depth > 0 {
        for j in count {
            if j > 0 { children.push(','); }
            append_node_json(children,str(path,"/filterValue[",j+1,"]"),"filtervalue","filter-value",
                             filter_value(filter,col.first+j),0);
        }
    }
    append_node_json(out,path,"filtercolumn","filter-column",col.kind[..],count,children[..],info[..]);
}

fn filter_node(filter: const AutoFilter&, path: const u8[:], depth: i64, out: u8[>..]&) {
    var info: u8[>..] = [];
    var value: u8[>..] = [];
    for field in split(FILTER_FIELDS,' ') {
        if filter_field(filter,-1,field,value) { format_property(info,field,value[..]); }
    }
    info.push('}');
    var children: u8[>..] = [];
    if depth > 0 {
        for col,i in filter.columns {
            if i > 0 { children.push(','); }
            filter_column_node(filter,i,str(path,"/filterColumn[",col.column+1,"]")[..],depth-1,children);
        }
    }
    append_node_json(out,path,"autofilter","auto-filter",filter.refs[..],filter.columns.len,children[..],info[..]);
}

fn get_filter_node(filter: const AutoFilter&, path: const u8[:], segment: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    if filter.refs.len == 0 { return false; }
    if segment.len == 0 { filter_node(filter,path,depth,out); return true; }
    let slash = find(segment,"/");
    let first = if slash < 0 { segment } else { segment[..slash] };
    let id = parse_one_based_index(formula::lower_ascii(first)[..],"filtercolumn[");
    if id < 1 || !sheet_equal(first,str("filterColumn[",id,"]")[..]) { return false; }
    let child = str(path,"/filterColumn[",id,"]");
    for col,i in filter.columns {
        if col.column != id-1 { continue; }
        if slash < 0 { filter_column_node(filter,i,child[..],depth,out); return true; }
        let last = segment[slash+1..];
        let n = parse_one_based_index(formula::lower_ascii(last)[..],"filtervalue[");
        if col.kind[..] != "values" || n < 1 || n > col.count || !sheet_equal(last,str("filterValue[",n,"]")[..]) { return false; }
        append_node_json(out,str(child[..],"/filterValue[",n,"]"),"filtervalue","filter-value",filter_value(filter,col.first+n-1),0);
        return true;
    }
    return false;
}

fn filter_matches(filter: const AutoFilter&, index: i64, path: const u8[:], text: const u8[:], filters: const u8[:]) -> bool {
    var cursor = 0;
    var key: u8[>..] = [];
    var expected: u8[>..] = [];
    var value: u8[>..] = [];
    var presence = false;
    while cursor < filters.len {
        if !next_sheet_filter(filters,cursor,key,expected,presence) { return false; }
        value.clear();
        if sheet_equal(key[..],"path") { value.append(path); }
        else if sheet_equal(key[..],"text") || sheet_equal(key[..],"value") { value.append(text); }
        else if index < -1 || !filter_field(filter,index,key[..],value) { return false; }
        if presence {
            if value.len == 0 || value[..] == "false" { return false; }
        } else if !sheet_equal(value[..],expected[..]) { return false; }
    }
    return true;
}

fn filter_query(selector: const u8[:]) -> bool {
    let bracket = find(selector,"[");
    let tag = if bracket < 0 { selector } else { selector[..bracket] };
    return sheet_equal(tag,"autofilter") || sheet_equal(tag,"filtercolumn") || sheet_equal(tag,"filtervalue");
}

fn query_filter_nodes(filter: const AutoFilter&, path: const u8[:], selector: const u8[:], limit: i64,
                      out: u8[>..]&, total: i64&) -> bool {
    let bracket = find(selector,"[");
    let tag = if bracket < 0 { selector } else { selector[..bracket] };
    let filters = selector[tag.len..];
    if !valid_sheet_filters(filters) { return false; }
    if filter.refs.len == 0 { return true; }
    if sheet_equal(tag,"autofilter") {
        if !filter_matches(filter,-1,path,filter.refs[..],filters) { return true; }
        total++;
        if total <= limit {
            if out.len > 0 { out.push(','); }
            filter_node(filter,path,0,out);
        }
        return true;
    }
    for col,i in filter.columns {
        let child = str(path,"/filterColumn[",col.column+1,"]");
        if sheet_equal(tag,"filtercolumn") {
            if !filter_matches(filter,i,child[..],col.kind[..],filters) { continue; }
            total++;
            if total > limit { continue; }
            if out.len > 0 { out.push(','); }
            filter_column_node(filter,i,child[..],0,out);
        } else if sheet_equal(tag,"filtervalue") && col.kind[..] == "values" {
            for j in col.count {
                let text = filter_value(filter,col.first+j);
                let item = str(child[..],"/filterValue[",j+1,"]");
                if !filter_matches(filter,-2,item[..],text,filters) { continue; }
                total++;
                if total > limit { continue; }
                if out.len > 0 { out.push(','); }
                append_node_json(out,item[..],"filtervalue","filter-value",text,0);
            }
        }
    }
    return true;
}

fn filter_selector(selector: const u8[:]) -> bool {
    let parent = named_base(selector);
    let gt = find(parent,">");
    return filter_query(if gt < 0 { selector } else { trim(selector[gt+1..]) });
}

fn query_filters(book: const opc::Book&, sheets: const SheetList&, selector: const u8[:],
                 limit: i64, out: u8[>..]&, total: i64&) -> bool {
    let gt = find(named_base(selector),">");
    let parent = if gt < 0 { "" } else { trim(selector[..gt]) };
    let child = if gt < 0 { selector } else { trim(selector[gt+1..]) };
    let tag = named_base(child);
    if !valid_sheet_filters(child[tag.len..]) { return false; }
    let sheet = sheet_equal(parent,"sheet") && sheet_equal(tag,"autofilter");
    let table = sheet_equal(parent,"table") && sheet_equal(tag,"autofilter");
    let both = gt < 0 || (sheet_equal(parent,"autofilter") && sheet_equal(tag,"filtercolumn")) ||
               (sheet_equal(parent,"filtercolumn") && sheet_equal(tag,"filtervalue"));
    for i in sheets.items.len {
        let name = sheet_name(sheets,i);
        let part = sheet_part(sheets,i);
        if sheet || both {
            var filter = AutoFilter { .. };
            if !read_filter(opc::read(book,part),filter) ||
               !query_filter_nodes(filter,str("/",name,"/autofilter")[..],child,limit,out,total) { return false; }
        }
        if (table || both) && !query_table_nodes(book,part,name,child,limit,out,total) { return false; }
    }
    return true;
}
