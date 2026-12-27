// Read the workbook's name table without losing its source order or XML offsets.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import .named_identity;
import .validation;

struct NamedRecord {
    span: xml_dom::Span,
    local: i64,
    name_start: i64,
    ref_start: i64,
    comment_start: i64,
    key_start: i64,
    end: i64,
    has_comment: bool,
    volatile: bool,
}

root struct NamedRanges {
    pool: u8[>..] = [],
    items: NamedRecord[>..] = [],
    workbook: xml_dom::Span = xml_dom::Span { .. },
    group: xml_dom::Span = xml_dom::Span { .. },
    unknown: bool = false,
}

root struct NamedValue {
    name: u8[>..] = [],
    reference: u8[>..] = [],
    scope: u8[>..] = [],
    comment: u8[>..] = [],
    local: i64 = -1,
    has_comment: bool = false,
    volatile: bool = false,
}

fn named_scope(sheets: const SheetList&, local: i64) -> u8[>..] {
    if local < 0 { return str("workbook"); }
    let sheet = sheet_name(sheets,local);
    if sheet_equal(sheet,"workbook") { return str("worksheet:",sheet); }
    return str(sheet);
}

fn named_key(table: const NamedRanges&, index: i64) -> const u8[:] {
    let rec = table.items[index];
    return table.pool[rec.key_start..rec.end];
}

fn named_record(table: const NamedRanges&, sheets: const SheetList&, index: i64, value: NamedValue&) {
    let rec = table.items[index];
    value.name.append(table.pool[rec.name_start..rec.ref_start]);
    value.reference.append(table.pool[rec.ref_start..rec.comment_start]);
    value.comment.append(table.pool[rec.comment_start..rec.key_start]);
    value.has_comment = rec.has_comment;
    value.volatile = rec.volatile;
    value.local = rec.local;
    value.scope.append(named_scope(sheets,rec.local)[..]);
}

// An extension may use the same local name as a workbook property.
fn workbook_child(src: const u8[:], tag: const u8[:]) -> xml_dom::Span,bool {
    var result = xml_dom::Span { .. };
    var candidates: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,tag,2,candidates) { return result,false; }
    if candidates.len == 0 { return result,true; }
    var parser = xml::parser_new(src);
    var root = xml::next_token(parser);
    while root.kind != xml::TOK_START_ELEM {
        if root.kind == xml::TOK_ERR || root.kind == xml::TOK_EOF { return result,false; }
        root = xml::next_token(parser);
    }
    let ns = validation_namespace(src,root);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    for candidate in candidates {
        let element = src[candidate.start..candidate.end];
        var child = xml::parser_new(element);
        if validation_namespace(element,xml::next_token(child),attrs)[..] != ns[..] { continue; }
        if result.end > 0 { return result,false; }
        result = candidate;
    }
    return result,true;
}

fn has_defined_names(src: const u8[:]) -> bool {
    let names,valid = workbook_child(src,"definedNames");
    return !valid || names.end > 0;
}

fn read_named_ranges(book: const opc::Book&, sheets: const SheetList&, table: NamedRanges&) -> const u8[:] {
    let src = opc::read(book,"xl/workbook.xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"workbook",1,spans) || spans.len != 1 { return NAME_INVALID; }
    table.workbook = spans[0];
    let g,valid = workbook_child(src,"definedNames");
    if !valid { return NAME_INVALID; }
    if g.end == 0 { return ""; }
    table.group = g;
    let root = src[table.workbook.start..table.workbook.end];
    let group = src[g.start..g.end];
    var parser = xml::parser_new(root);
    let ns = validation_namespace(root,xml::next_token(parser));
    let attrs = validation_attrs(root);
    let scope = validation_attrs(group);
    if !xml_dom::find_spans_at_depth(group,"definedName",2,spans) { return NAME_INVALID; }
    var cursor = g.inner_start;
    var order: i64[>..] = [];
    for item in spans {
        let fragment = group[item.start..item.end];
        var child = xml::parser_new(fragment);
        if validation_namespace(fragment,xml::next_token(child),attrs,scope)[..] != ns[..] { continue; }
        if table.items.len >= NAME_LIMIT { return NAME_LIMIT_ERROR; }
        let sp = xml_dom::Span { start: g.start+item.start, end: g.start+item.end, inner_start: g.start+item.inner_start,
                                 inner_end: g.start+item.inner_end, depth: 3 };
        if trim(src[cursor..sp.start]).len > 0 { table.unknown = true; }
        cursor = sp.end;
        let fields = validation_attrs(fragment);
        let name = xml_dom::get_attr(fields,"name");
        if !valid_defined_name(name[..]) { return NAME_INVALID; }
        var local = -1;
        let sheet = xml_dom::get_attr(fields,"localSheetId","\x00");
        if sheet[..] != "\x00" {
            if !named_digits(sheet[..]) { return NAME_INVALID; }
            let index,ok = parse_int(sheet[..]);
            if !ok || index < 0 || index >= sheets.items.len { return NAME_INVALID; }
            local = index;
        }
        let comment = xml_dom::get_attr(fields,"comment","\x00");
        let has_comment = comment[..] != "\x00";
        if has_comment && !valid_named_text(comment[..],false) { return NAME_INVALID; }
        var volatile = false;
        if !validation_bool(xml_dom::get_attr(fields,"function","0")[..],volatile) { return NAME_INVALID; }
        let start = table.pool.len;
        table.pool.append(name[..]);
        let ref_start = table.pool.len;
        if !direct_xml_text(src[sp.inner_start..sp.inner_end],table.pool) ||
           !valid_named_text(table.pool[ref_start..],true) { return NAME_INVALID; }
        let comment_start = table.pool.len;
        if has_comment { table.pool.append(comment[..]); }
        let key_start = table.pool.len;
        format(table.pool,local,":",formula::lower_ascii(name[..])[..]);
        order.push(table.items.len);
        table.items.push(NamedRecord { span: sp, local: local, name_start: start, ref_start: ref_start,
            comment_start: comment_start, key_start: key_start, end: table.pool.len, has_comment: has_comment, volatile: volatile });
    }
    if trim(src[cursor..g.inner_end]).len > 0 { table.unknown = true; }
    sort(order[..]) { a,b => compare(named_key(table,a),named_key(table,b)) < 0 }
    for i in order.len {
        if i > 0 && named_key(table,order[i-1]) == named_key(table,order[i]) { return NAME_DUPLICATE; }
    }
    return "";
}

fn resolve_named_range(table: const NamedRanges&, sheets: const SheetList&, selected: NamedSelector&) -> const u8[:] {
    if selected.name.len == 0 {
        return if selected.position > table.items.len { NAME_MISSING } else { "" };
    }
    for rec,i in table.items {
        if !sheet_equal(table.pool[rec.name_start..rec.ref_start],selected.name[..]) { continue; }
        if selected.scope.len > 0 && !sheet_equal(named_scope(sheets,rec.local)[..],selected.scope[..]) { continue; }
        selected.position = i+1;
        selected.matches++;
    }
    if selected.matches == 0 { return NAME_MISSING; }
    if selected.matches > 1 { return NAME_AMBIGUOUS; }
    return "";
}

fn named_node(value: const NamedValue&, out: u8[>..]&) {
    var info: u8[>..] = [];
    format_property(info,"name",value.name[..]);
    format_property(info,"ref",value.reference[..]);
    format_property(info,"scope",value.scope[..]);
    format_property(info,"volatile",str(value.volatile)[..]);
    if value.has_comment {
        info.append(",\"comment\":");
        json::format_string(info,value.comment[..]);
    }
    if named_reserved(value.name[..]) { format_property(info,"protected","true"); }
    info.push('}');
    let path = named_path(value.name[..],value.scope[..]);
    let preview = str(value.name[..]," → ",value.reference[..]);
    append_node_json(out,path[..],"namedrange","named-range",value.reference[..],0,"",info[..],preview[..]);
}

fn named_collection(table: const NamedRanges&, sheets: const SheetList&, depth: i64, out: u8[>..]&) {
    var children: u8[>..] = [];
    if depth > 0 {
        for i in table.items.len {
            if i > 0 { children.push(','); }
            var value = NamedValue { .. };
            named_record(table,sheets,i,value);
            named_node(value,children);
        }
    }
    append_node_json(out,"/namedrange","namedranges","named-range-collection","",table.items.len,children[..]);
}

fn get_named_range(book: const opc::Book&, sheets: const SheetList&, path: const u8[:], depth: i64,
                   selected: NamedSelector&, out: u8[>..]&) -> const u8[:] {
    if !named_selector(path,selected) { return "use.office.path_invalid"; }
    var table = NamedRanges { .. };
    let error = read_named_ranges(book,sheets,table);
    if error.len > 0 { return error; }
    let lookup = resolve_named_range(table,sheets,selected);
    if lookup.len > 0 { return lookup; }
    if selected.position == 0 { named_collection(table,sheets,depth,out); }
    else {
        var value = NamedValue { .. };
        named_record(table,sheets,selected.position-1,value);
        named_node(value,out);
    }
    return "";
}

fn named_query(selector: const u8[:]) -> bool {
    let base = named_base(selector);
    return sheet_equal(base,"namedrange") || sheet_equal(base,"definedname") || sheet_equal(base,"named-range") ||
           sheet_equal(base,"defined-name") || sheet_equal(base,"namedranges") || sheet_equal(base,"definednames");
}

fn named_filter(value: const NamedValue&, key: const u8[:], expected: const u8[:], presence: bool) -> bool {
    if sheet_equal(key,"name") { return presence || sheet_equal(expected,value.name[..]); }
    if sheet_equal(key,"scope") { return presence || sheet_equal(expected,value.scope[..]); }
    if sheet_equal(key,"type") { return presence || sheet_equal(expected,"namedrange"); }
    if sheet_equal(key,"path") { return presence || sheet_equal(expected,named_path(value.name[..],value.scope[..])[..]); }
    if sheet_equal(key,"ref") || sheet_equal(key,"text") || sheet_equal(key,"value") {
        return if presence { value.reference[..] != "false" } else { sheet_equal(expected,value.reference[..]) };
    }
    if sheet_equal(key,"comment") { return value.has_comment && (if presence { value.comment.len > 0 && value.comment[..] != "false" } else { sheet_equal(expected,value.comment[..]) }); }
    if sheet_equal(key,"volatile") { return if presence { value.volatile } else { sheet_equal(expected,str(value.volatile)[..]) }; }
    if sheet_equal(key,"protected") { return named_reserved(value.name[..]) && (presence || sheet_equal(expected,"true")); }
    return false;
}

fn named_matches(value: const NamedValue&, filters: const u8[:]) -> bool {
    var cursor = 0;
    var key: u8[>..] = [];
    var expected: u8[>..] = [];
    var presence = false;
    while cursor < filters.len {
        if !next_sheet_filter(filters,cursor,key,expected,presence) ||
           !named_filter(value,key[..],expected[..],presence) { return false; }
    }
    return true;
}

fn query_named_ranges(book: const opc::Book&, sheets: const SheetList&, selector: const u8[:], limit: i64,
                      out: u8[>..]&, total: i64&) -> bool {
    var table = NamedRanges { .. };
    if read_named_ranges(book,sheets,table).len > 0 { return false; }
    let base = named_base(selector);
    let filters = selector[base.len..];
    if sheet_equal(base,"namedranges") || sheet_equal(base,"definednames") {
        if filters.len == 0 && table.items.len > 0 {
            total = 1;
            if limit > 0 { named_collection(table,sheets,0,out); }
        }
        return true;
    }
    for i in table.items.len {
        var value = NamedValue { .. };
        named_record(table,sheets,i,value);
        if !named_matches(value,filters) { continue; }
        total++;
        if total > limit { continue; }
        if total > 1 { out.push(','); }
        named_node(value,out);
    }
    return true;
}
