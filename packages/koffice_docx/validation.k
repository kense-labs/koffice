// SpreadsheetML validation records shared by semantic reads and worksheet edits.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import .cell_range;

root struct ValidationRule {
    kind: u8[>..] = [],
    op: u8[>..] = [],
    refs: u8[>..] = [],
    first: u8[>..] = [],
    second: u8[>..] = [],
    prompt_title: u8[>..] = [],
    prompt: u8[>..] = [],
    error_title: u8[>..] = [],
    message: u8[>..] = [],
    style: u8[>..] = [],
    blank: bool = true,
    input: bool = true,
    alert: bool = true,
    dropdown: bool = true,
}

struct ValidationArea {
    rect: CellRect,
    index: i64,
}

fn validation_refs(value: const u8[:], index: i64, areas: ValidationArea[>..]&) -> const u8[:] {
    let limit = "use.office.spreadsheet_validation_range_invalid";
    let start = areas.len;
    var i = 0;
    while i < value.len {
        if value[i] == ' ' || (value[i] >= 9 && value[i] <= 13) { i++; continue; }
        let from = i;
        while i < value.len && value[i] != ' ' && (value[i] < 9 || value[i] > 13) { i++; }
        var area = CellRect { .. };
        if areas.len-start >= 1024 { return limit; }
        if !parse_rect(value[from..i],area) {
            // A malformed cell and a well-formed address past XFD have distinct CLI errors.
            for cell in split(value[from..i],':') {
                var n = 0;
                while n < cell.len && ((cell[n] >= 'A' && cell[n] <= 'Z') || (cell[n] >= 'a' && cell[n] <= 'z')) { n++; }
                if n == 0 || n == cell.len { break; }
                for ch in cell[n..] {
                    if ch < '0' || ch > '9' { return "use.office.spreadsheet_cell_reference_invalid"; }
                }
                var probe = CellRect { .. };
                if !parse_rect(str(cell[..n],"1")[..],probe) { return "use.office.spreadsheet_column_invalid"; }
                if !parse_rect(cell,probe) { break; }
            }
            return "use.office.spreadsheet_cell_reference_invalid";
        }
        areas.push(ValidationArea { rect: area, index: index });
    }
    return if areas.len > start { "" } else { limit };
}

fn canonical_refs(areas: const ValidationArea[:], refs: u8[>..]&) {
    refs.clear();
    for area,i in areas {
        if i > 0 { refs.push(' '); }
        refs.append(rect_ref(area.rect)[..]);
    }
}

// Resolve each element against the nearest declaration. An empty default
// namespace on a child must also shadow the worksheet's default namespace.
fn validation_namespace(src: const u8[:], tag: xml::Token, root: const u8[:] = "", group: const u8[:] = "") -> u8[>..] {
    let name = src[tag.name_start..tag.name_start+tag.name_len];
    let colon = find(name,":");
    var key = str("xmlns");
    if colon >= 0 { format(key,":",name[..colon]); }
    let inherited = xml_dom::get_attr(root,key[..]);
    let parent = xml_dom::get_attr(group,key[..],inherited[..]);
    return xml_dom::get_attr(src[tag.data_start..tag.data_start+tag.data_len],key[..],parent[..]);
}

fn validation_spans(src: const u8[:], groups: xml_dom::Span[>..]&, rules: xml_dom::Span[>..]&, adding: bool = false) -> bool {
    rules.clear();
    if !xml_dom::find_spans_at_depth(src,"dataValidations",2,groups) || groups.len > 1 { return false; }
    if groups.len == 0 { return true; }
    var parser = xml::parser_new(src);
    var root = xml::next_token(parser);
    while root.kind != xml::TOK_START_ELEM {
        if root.kind == xml::TOK_ERR || root.kind == xml::TOK_EOF { return false; }
        root = xml::next_token(parser);
    }
    let ns = validation_namespace(src,root);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    let g = groups[0];
    let group = src[g.start..g.end];
    var container = xml::parser_new(group);
    let tag = xml::next_token(container);
    if validation_namespace(group,tag,attrs)[..] != ns[..] {
        groups.clear();
        return !adding;
    }
    let scope = group[tag.data_start..tag.data_start+tag.data_len];
    if !xml_dom::find_spans_at_depth(group,"dataValidation",2,rules) { return false; }
    var count = 0;
    for i in rules.len {
        let part = rules[i];
        let item = group[part.start..part.end];
        var child = xml::parser_new(item);
        if validation_namespace(item,xml::next_token(child),attrs,scope)[..] != ns[..] { continue; }
        if count >= 65534 { return false; }
        rules[count] = part;
        rules[count].start += g.start;
        rules[count].inner_start += g.start;
        rules[count].inner_end += g.start;
        rules[count].end += g.start;
        count++;
    }
    rules.resize(count,xml_dom::Span { .. });
    return true;
}

fn validation_attrs(src: const u8[:]) -> const u8[:] {
    var parser = xml::parser_new(src);
    let t = xml::next_token(parser);
    return src[t.data_start..t.data_start+t.data_len];
}

fn validation_bool(value: const u8[:], out: bool&) -> bool {
    out = value == "1" || value == "true";
    return out || value == "0" || value == "false";
}

fn validation_formula(rule: const u8[:], name: const u8[:], out: u8[>..]&) -> bool {
    var parts: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rule,name,2,parts) || parts.len > 1 { return false; }
    if parts.len == 0 { return true; }
    let text = rule[parts[0].inner_start..parts[0].inner_end];
    return find(text,"<") < 0 && xml::unescape(text,out);
}

fn read_validation(rule: const u8[:], value: ValidationRule&) -> bool {
    let attrs = validation_attrs(rule);
    value.kind.append(xml_dom::get_attr(attrs,"type")[..]);
    let kind = value.kind[..];
    let compare = kind == "whole" || kind == "decimal" || kind == "date" || kind == "time" || kind == "textLength";
    if !compare && kind != "list" && kind != "custom" { return false; }
    value.op.append(xml_dom::get_attr(attrs,"operator")[..]);
    if value.op.len == 0 && compare { value.op.append("between"); }
    let op = value.op[..];
    if op.len > 0 && op != "between" && op != "notBetween" && op != "equal" && op != "notEqual" &&
       op != "lessThan" && op != "lessThanOrEqual" && op != "greaterThan" && op != "greaterThanOrEqual" { return false; }
    var areas: ValidationArea[>..] = [];
    if validation_refs(xml_dom::get_attr(attrs,"sqref")[..],1,areas).len > 0 { return false; }
    canonical_refs(areas[..],value.refs);
    value.style.append(xml_dom::get_attr(attrs,"errorStyle","stop")[..]);
    if value.style[..] != "stop" && value.style[..] != "warning" && value.style[..] != "information" { return false; }
    value.prompt_title.append(xml_dom::get_attr(attrs,"promptTitle")[..]);
    value.prompt.append(xml_dom::get_attr(attrs,"prompt")[..]);
    value.error_title.append(xml_dom::get_attr(attrs,"errorTitle")[..]);
    value.message.append(xml_dom::get_attr(attrs,"error")[..]);
    var hide = false;
    if !validation_bool(xml_dom::get_attr(attrs,"showDropDown","0")[..],hide) { return false; }
    value.dropdown = !hide;
    return value.refs.len > 0 &&
        validation_bool(xml_dom::get_attr(attrs,"allowBlank","0")[..],value.blank) &&
        validation_bool(xml_dom::get_attr(attrs,"showInputMessage","0")[..],value.input) &&
        validation_bool(xml_dom::get_attr(attrs,"showErrorMessage","0")[..],value.alert) &&
        validation_formula(rule,"formula1",value.first) && validation_formula(rule,"formula2",value.second);
}
