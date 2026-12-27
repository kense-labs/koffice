// Resolve one worksheet rule in document order. Priorities are independent of
// that order and remain stable when rules are removed or replaced.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import koffice_opc;
import .ops;
import .sort;
import .merges;
import .delimited;
import .sheet_io;
import .conditional_rules;
import .conditional_xml;
import .conditional_dxf;

root struct ConditionalEdit {
    part: u8[>..] = [],
    sheet: u8[>..] = [],
    refs: u8[>..] = [],
    index: i64 = 0,
    priority: i64 = 0,
    item: xml_dom::Span = xml_dom::Span { .. },
    group: xml_dom::Span = xml_dom::Span { .. },
    add: bool = false,
    shared: bool = false,
    mutable: bool = true,
    invalid_sheet: bool = false,
    portable_xml: bool = false,
}

fn conditional_target(path: const u8[:]) -> i64 {
    if !starts_with(path,"/") { return -1; }
    let slash = find(path[1..],"/")+1;
    if slash <= 1 { return -1; }
    return ooxml::conditional_index(path[slash+1..]);
}

// Preserve the previous serialization if any existing rule cannot be
// reconstructed exactly. Group and rule spans are in document order.
fn portable_rules(book: const opc::Book&, src: const u8[:], groups: const xml_dom::Span[:],
                  rules: const xml_dom::Span[:]) -> bool {
    var styles = ooxml::DifferentialStyles { .. };
    var rendered: u8[>..] = [];
    var g = 0;
    for item in rules {
        while g < groups.len && item.start >= groups[g].inner_end { g++; }
        if g >= groups.len || item.start < groups[g].inner_start || item.end > groups[g].inner_end { return false; }
        var rule = ooxml::ConditionalRule { .. };
        if !ooxml::read_conditional_cached(book,src,groups[g],item,styles,rule) || !rule.mutable { return false; }
        let original = src[item.start..item.end];
        rendered.clear();
        conditional_xml(xlsx_io::prefix(original),"",rule,rendered,true);
        if rendered[..] != original { return false; }
    }
    return true;
}

fn open_conditional(book: const opc::Book&, path: const u8[:], add: bool, edit: ConditionalEdit&,
                    rule: ooxml::ConditionalRule&, portable_xml: bool = false) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if !starts_with(path,"/") || path.len <= 1 { return "use.office.path_invalid"; }
    let index = if add { 0 } else { conditional_target(path) };
    if index < 0 || (add && find(path[1..],"/") >= 0) { return "use.office.mutation_path_unsupported"; }
    let sheet = if add { path } else { path[..find(path[1..],"/")+1] };
    let id = find_sheet_part(book,sheet,edit.part);
    if id < 0 { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return CF_INVALID; }
    edit.sheet.append(ooxml::sheet_name(sheets,id));
    let src = opc::read(book,edit.part[..]);
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    if !ooxml::conditional_spans(src,groups,rules) {
        if rules.len >= 65534 { return CF_LIMIT; }
        // A read-only semantic rule can be addressed even when its priority
        // is malformed. Never allow the relaxed index to authorize a write.
        if add || !ooxml::conditional_spans(src,groups,rules,false) { return CF_INVALID; }
        edit.invalid_sheet = true;
    }
    edit.portable_xml = portable_xml && !native_template::matches(book) && portable_rules(book,src,groups[..],rules[..]);
    edit.add = add;
    if add {
        if rules.len >= 65534 { return CF_LIMIT; }
        var highest = 0;
        for sp in rules {
            let priority = xlsx_io::attr(src[sp.start..sp.end],"priority");
            highest = max(highest,ooxml::conditional_uint(priority[..],4294967295));
        }
        if highest >= 4294967295 { return "use.office.spreadsheet_conditional_format_priority_exhausted"; }
        edit.priority = highest+1;
        edit.index = rules.len+1;
        return "";
    }
    if index > rules.len { return "use.office.node_not_found"; }
    edit.index = index;
    let item = rules[index-1];
    edit.item = item;
    for group in groups {
        if item.start < group.inner_start || item.end > group.inner_end { continue; }
        edit.group = group;
        edit.shared = (index > 1 && rules[index-2].start >= group.inner_start) ||
                      (index < rules.len && rules[index].end <= group.inner_end);
        if !ooxml::read_conditional(book,src,group,item,rule) { return CF_INVALID; }
        if edit.invalid_sheet && rule.mutable { return CF_INVALID; }
        edit.refs.append(rule.refs[..]);
        edit.priority = rule.priority;
        edit.mutable = rule.mutable;
        return "";
    }
    return CF_INVALID;
}

fn cf_known_attrs(attrs: const u8[:], allowed: const u8[:]) -> bool {
    var key: u8[>..] = [];
    var val: u8[>..] = [];
    var pos = 0;
    while xml::next_attr(attrs,pos,key,val) {
        if find(allowed,str(" ",key[..]," ")[..]) < 0 { return false; }
    }
    return trim(attrs[pos..]).len == 0;
}

// Reject a destructive rewrite if the old rule contains content our serializer
// cannot carry across. Unknown attributes on cfRule itself are copied verbatim.
fn cf_owned_children(src: const u8[:]) -> bool {
    let p = xlsx_io::prefix(src);
    var parser = xml::parser_new(src);
    var depth = 0;
    var child: const u8[:] = src[..0];
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF { return depth == 0; }
        if t.kind == xml::TOK_END_ELEM { depth--; continue; }
        let attrs = src[t.data_start..t.data_start+t.data_len];
        if t.kind == xml::TOK_TEXT {
            if !(depth == 2 && child == "formula") && trim(attrs).len > 0 { return false; }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { return false; }
        let name = src[t.name_start..t.name_start+t.name_len];
        let local = xml_dom::local_name(name);
        if name[..name.len-local.len] != p { return false; }
        if depth == 1 {
            child = local;
            if child == "formula" || child == "colorScale" {
                if trim(attrs).len > 0 { return false; }
            } else if child == "dataBar" {
                if !cf_known_attrs(attrs," showValue minLength maxLength ") { return false; }
            } else if child == "iconSet" {
                if !cf_known_attrs(attrs," showValue iconSet reverse ") { return false; }
            } else { return false; }
        } else if depth == 2 {
            if child == "formula" { return false; }
            if local == "cfvo" {
                if !cf_known_attrs(attrs," type val ") { return false; }
            } else if local == "color" && child != "iconSet" {
                if !cf_known_attrs(attrs," rgb ") { return false; }
            } else { return false; }
        } else if depth > 2 { return false; }
        if t.kind == xml::TOK_START_ELEM { depth++; }
    }
}

fn cf_insert(src: const u8[:], rule: const ooxml::ConditionalRule&, out: u8[>..]&, native: bool) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"worksheet",1,spans) || spans.len != 1 { return false; }
    let root = spans[0];
    let p = xlsx_io::prefix(src[root.start..root.end]);
    var entry: u8[>..] = [];
    format(entry,"<",p,"conditionalFormatting sqref=\"",rule.refs[..],"\">");
    conditional_xml(p,"",rule,entry,native);
    format(entry,"</",p,"conditionalFormatting>");
    var at = worksheet_position(src,root,false);
    if !xml_dom::find_spans_at_depth(src,"dataValidations",2,spans) { return false; }
    if spans.len > 0 { at = min(at,spans[0].start); }
    xlsx_io::insert_child(src,root,at,entry[..],out);
    return true;
}

fn cf_replace(src: const u8[:], edit: const ConditionalEdit&, rule: const ooxml::ConditionalRule&, out: u8[>..]&, native: bool) -> bool {
    let g = edit.group;
    let item = edit.item;
    if edit.refs[..] != rule.refs[..] {
        out.append(src[..g.start]);
        if !replace_reference(src[g.start..g.inner_start],"sqref",rule.refs[..],out) { return false; }
        out.append(src[g.inner_start..item.start]);
    } else { out.append(src[..item.start]); }
    let old = src[item.start..item.end];
    conditional_xml(xlsx_io::prefix(old),old,rule,out,native);
    out.append(src[item.end..]);
    return true;
}

fn save_conditional(book: opc::Book&, edit: const ConditionalEdit&, rule: ooxml::ConditionalRule&, remove: bool) -> const u8[:] {
    if edit.index <= 0 || (remove && edit.add) { return CF_INVALID; }
    if !remove && !edit.mutable { return "use.cli.invalid_usage"; }
    if edit.invalid_sheet { return CF_INVALID; }
    if !remove {
        let issue = normalize_conditional(rule);
        if issue.len > 0 { return issue; }
        rule.priority = edit.priority;
    }
    let item = edit.item;
    let g = edit.group;
    var out: u8[>..] = [];
    if !edit.add {
        let src = opc::read(book,edit.part[..]);
        if !cf_owned_children(src[item.start..item.end]) { return CF_UNKNOWN; }
        if !remove && edit.refs[..] != rule.refs[..] && edit.shared {
            return "use.office.spreadsheet_conditional_format_shared_range";
        }
        if !edit.shared && (remove || edit.refs[..] != rule.refs[..]) {
            if trim(src[g.inner_start..item.start]).len > 0 || trim(src[item.end..g.inner_end]).len > 0 { return CF_UNKNOWN; }
            if remove && !cf_known_attrs(ooxml::validation_attrs(src[g.start..g.end])," sqref ") { return CF_UNKNOWN; }
        }
        if remove { xml_dom::replace_span(src,if edit.shared { item } else { g },"",out); }
    }
    if !remove {
        let native = edit.portable_xml || native_template::matches(book);
        let issue = conditional_dxf(book,rule);
        if issue.len > 0 { return issue; }
        // Appending a style part can move the OPC buffer. Reacquire the sheet.
        let src = opc::read(book,edit.part[..]);
        if edit.add {
            if !cf_insert(src,rule,out,native) { return CF_INVALID; }
        } else if !cf_replace(src,edit,rule,out,native) { return CF_INVALID; }
    }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,edit.part[..],out[..]) { return CF_INVALID; }
    return "";
}
