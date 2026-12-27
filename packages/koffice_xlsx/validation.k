// Worksheet validation edits operate on a single resolved part and preserve
// unrelated ranges, attributes and package members.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import koffice_opc;
import .cell_formats;
import .delimited;
import .sheet_io;
import .merges;
import .ops;
import .validation_rules;

const VALIDATION_UNKNOWN: const u8[:] = "use.office.spreadsheet_validation_unknown_content";

root struct ValidationEdit {
    part: u8[>..] = [],
    sheet: u8[>..] = [],
    groups: xml_dom::Span[>..] = [],
    rules: xml_dom::Span[>..] = [],
    index: i64 = 0,
    requested: ooxml::CellRect = ooxml::CellRect { .. },
    existing: ooxml::CellRect = ooxml::CellRect { .. },
}

fn validation_target(path: const u8[:]) -> i64 {
    if !starts_with(path,"/") { return -1; }
    let slash = find(path[1..],"/")+1;
    if slash <= 1 { return -1; }
    return ooxml::validation_index(path[slash+1..]);
}

fn open_validation(book: const opc::Book&, path: const u8[:], add: bool, edit: ValidationEdit&, rule: ooxml::ValidationRule&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if !starts_with(path,"/") || path.len <= 1 { return "use.office.path_invalid"; }
    let index = if add { 0 } else { validation_target(path) };
    if index < 0 { return "use.office.path_invalid"; }
    let sheet = if add { path } else { path[..find(path[1..],"/")+1] };
    let id = find_sheet_part(book,sheet,edit.part);
    if id < 0 { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return VALIDATION_INVALID; }
    edit.sheet.append(ooxml::sheet_name(sheets,id));
    let src = opc::read(book,edit.part[..]);
    if !ooxml::validation_spans(src,edit.groups,edit.rules,add) { return VALIDATION_INVALID; }
    if add {
        if edit.rules.len >= 65534 { return "use.office.spreadsheet_validation_limit"; }
        edit.index = edit.rules.len+1;
        rule.style.append("stop");
        return "";
    }
    if index > edit.rules.len { return "use.office.node_not_found"; }
    edit.index = index;
    let item = edit.rules[index-1];
    let old = src[item.start..item.end];
    if !known_validation_children(old) { return VALIDATION_UNKNOWN; }
    if !ooxml::read_validation(old,rule) { return VALIDATION_INVALID; }
    return "";
}

fn known_validation_children(src: const u8[:]) -> bool {
    let p = xlsx_io::prefix(src);
    var parser = xml::parser_new(src);
    let root = xml::next_token(parser);
    if root.kind == xml::TOK_SELF_CLOSE { return true; }
    var inside = false;
    var cursor = parser.pos;
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_ERR || t.kind == xml::TOK_EOF { return false; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE && t.kind != xml::TOK_END_ELEM { continue; }
        let start = xml_dom::find_tag_open(src,cursor,t.name_start);
        if inside {
            if t.kind != xml::TOK_END_ELEM || find(src[cursor..start],"<") >= 0 { return false; }
            inside = false;
        } else {
            if trim(src[cursor..start]).len > 0 { return false; }
            if t.kind == xml::TOK_END_ELEM { return true; }
            let name = src[t.name_start..t.name_start+t.name_len];
            if (name != str(p,"formula1")[..] && name != str(p,"formula2")[..]) ||
               trim(src[t.data_start..t.data_start+t.data_len]).len > 0 { return false; }
            inside = t.kind == xml::TOK_START_ELEM;
        }
        cursor = parser.pos;
    }
}

fn validation_overlap(edit: ValidationEdit&, requested: ooxml::CellRect, existing: ooxml::CellRect) -> const u8[:] {
    edit.requested = requested;
    edit.existing = existing;
    return VALIDATION_OVERLAP;
}

fn validation_ranges(src: const u8[:], edit: ValidationEdit&, rule: ooxml::ValidationRule&) -> const u8[:] {
    var requested: ooxml::ValidationArea[>..] = [];
    let error = ooxml::validation_refs(rule.refs[..],edit.index,requested);
    if error.len > 0 { return error; }
    ooxml::canonical_refs(requested[..],rule.refs);
    for a,i in requested {
        for j in i {
            if ooxml::overlaps(a.rect,requested[j].rect) { return validation_overlap(edit,a.rect,requested[j].rect); }
        }
    }
    var existing: ooxml::ValidationArea[>..] = [];
    for sp,i in edit.rules {
        if i+1 == edit.index { continue; }
        existing.clear();
        let refs = xlsx_io::attr(src[sp.start..sp.end],"sqref");
        if ooxml::validation_refs(refs[..],i+1,existing).len > 0 { return VALIDATION_INVALID; }
        for a in requested {
            for b in existing {
                if ooxml::overlaps(a.rect,b.rect) { return validation_overlap(edit,a.rect,b.rect); }
            }
        }
    }
    return "";
}

fn validation_attr(out: u8[>..]&, name: const u8[:], value: const u8[:]) {
    if value.len == 0 { return; }
    format(out," ",name,"=\"");
    escape_xml_into(value,out);
    out.push('"');
}

// Aster fingerprints each part and serializes rule attributes in qualified
// name order. Limit this to the generated opening tag on its own template.
struct RuleField {
    name: i64,
    value: i64,
    end: i64,
}

fn native_rule_fields(out: u8[>..]&, start: i64) {
    var fields: RuleField[>..] = [];
    var pool: u8[>..] = [];
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    while xml::next_attr(out[start..],pos,key,value) {
        let at = pool.len;
        pool.append(key[..]);
        let mid = pool.len;
        pool.append(value[..]);
        fields.push(RuleField { name:at, value:mid, end:pool.len });
    }
    if trim(out[start+pos..]).len > 0 { return; }
    sort(fields[..]) { a,b => compare(pool[a.name..a.value],pool[b.name..b.value]) < 0 }
    out.resize(start,0);
    for field in fields {
        format(out," ",pool[field.name..field.value],"=\"");
        ooxml_rich::escape_xml(pool[field.value..field.end],out,true);
        out.push('"');
    }
}

fn validation_xml(p: const u8[:], old: const u8[:], rule: const ooxml::ValidationRule&, out: u8[>..]&, native: bool = false) {
    format(out,"<",p,"dataValidation");
    let start = out.len;
    if old.len > 0 {
        copy_import_attrs(old," type operator sqref allowBlank showDropDown showInputMessage showErrorMessage promptTitle prompt errorTitle error errorStyle ",out);
    }
    validation_attr(out,"type",rule.kind[..]);
    validation_attr(out,"sqref",rule.refs[..]);
    validation_attr(out,"operator",rule.op[..]);
    validation_attr(out,"allowBlank",if rule.blank { "1" } else { "0" });
    validation_attr(out,"showInputMessage",if rule.input { "1" } else { "0" });
    validation_attr(out,"showErrorMessage",if rule.alert { "1" } else { "0" });
    if !rule.dropdown { validation_attr(out,"showDropDown","1"); }
    if rule.style[..] != "stop" { validation_attr(out,"errorStyle",rule.style[..]); }
    validation_attr(out,"promptTitle",rule.prompt_title[..]);
    validation_attr(out,"prompt",rule.prompt[..]);
    validation_attr(out,"errorTitle",rule.error_title[..]);
    validation_attr(out,"error",rule.message[..]);
    if native { native_rule_fields(out,start); }
    format(out,"><",p,"formula1>");
    ooxml_rich::escape_xml(rule.first[..],out,native);
    format(out,"</",p,"formula1>");
    if rule.second.len > 0 {
        format(out,"<",p,"formula2>");
        ooxml_rich::escape_xml(rule.second[..],out,native);
        format(out,"</",p,"formula2>");
    }
    format(out,"</",p,"dataValidation>");
}

fn save_validation(book: opc::Book&, edit: ValidationEdit&, rule: ooxml::ValidationRule&, remove: bool) -> const u8[:] {
    let src = opc::read(book,edit.part[..]);
    let add = edit.index > edit.rules.len;
    var out: u8[>..] = [];
    if remove {
        let g = edit.groups[0];
        let item = edit.rules[edit.index-1];
        if edit.rules.len == 1 {
            var extra: u8[>..] = [];
            copy_import_attrs(src[g.start..g.end]," count ",extra);
            if extra.len > 0 || trim(src[g.inner_start..item.start]).len > 0 ||
               trim(src[item.end..g.inner_end]).len > 0 { return VALIDATION_UNKNOWN; }
            xml_dom::replace_span(src,g,"",out);
        } else {
            out.append(src[..g.start]);
            if !style_attr(src[g.start..g.inner_start],"count",edit.rules.len-1,out) { return VALIDATION_INVALID; }
            out.append(src[g.inner_start..item.start]);
            out.append(src[item.end..]);
        }
    } else {
        let ranges = validation_ranges(src,edit,rule);
        if ranges.len > 0 { return ranges; }
        var date1904 = false;
        if rule.kind[..] == "date" && !workbook_date_system(book,date1904) { return VALIDATION_INVALID; }
        let error = normalize_validation(rule,date1904);
        if error.len > 0 { return error; }
        let native = native_template::matches(book);
        var entry: u8[>..] = [];
        if !add {
            let item = edit.rules[edit.index-1];
            let old = src[item.start..item.end];
            validation_xml(xlsx_io::prefix(old),old,rule,entry,native);
            xml_dom::replace_span(src,item,entry[..],out);
        } else if edit.groups.len > 0 {
            let g = edit.groups[0];
            var cursor = g.inner_start;
            for sp in edit.rules {
                if trim(src[cursor..sp.start]).len > 0 { return VALIDATION_UNKNOWN; }
                cursor = sp.end;
            }
            if trim(src[cursor..g.inner_end]).len > 0 { return VALIDATION_UNKNOWN; }
            let p = xlsx_io::prefix(src[g.start..g.end]);
            validation_xml(p,"",rule,entry,native);
            if !append_record(src,g,str(p,"dataValidations")[..],edit.rules.len,entry[..],out) { return VALIDATION_INVALID; }
        } else {
            var roots: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(src,"worksheet",1,roots) || roots.len != 1 { return VALIDATION_INVALID; }
            let root = roots[0];
            let p = xlsx_io::prefix(src[root.start..root.end]);
            format(entry,"<",p,"dataValidations count=\"1\">");
            validation_xml(p,"",rule,entry,native);
            format(entry,"</",p,"dataValidations>");
            xlsx_io::insert_child(src,root,worksheet_position(src,root,false),entry[..],out);
        }
    }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,edit.part[..],out[..]) { return VALIDATION_INVALID; }
    return "";
}
