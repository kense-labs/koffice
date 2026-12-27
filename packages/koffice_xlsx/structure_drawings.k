// Drawings store zero-based markers. Notes are deleted with the cell, while a
// picture whose marker falls inside a deletion is pinned to its leading edge.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import .structure_refs;

const SHIFT_DRAWING_INVALID: const u8[:] = "use.office.spreadsheet_drawing_invalid";
const SHIFT_VML_INVALID: const u8[:] = "use.office.spreadsheet_vml_invalid";

fn shift_marker(raw: const u8[:], edit: AxisShift) -> i64 {
    let n,valid = parse_int(trim(raw));
    if !valid || n < 0 || n >= axis_limit(edit) { return -1; }
    return axis_coordinate(n+1,edit);
}

fn shift_drawing(src: const u8[:], edit: AxisShift, out: u8[>..]&) -> const u8[:] {
    let field = if edit.rows { "row" } else { "col" };
    var nest = xml_dom::Nest { .. };
    var parser = xml::parser_new(src);
    var last = 0;
    loop {
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return SHIFT_DRAWING_INVALID; }
        if t.kind == xml::TOK_EOF { break; }
        if depth != 3 || t.kind != xml::TOK_START_ELEM { continue; }
        if xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]) != field { continue; }
        let parent = nest.names[2];
        let tag = xml_dom::local_name(src[parent.name_start..parent.name_start+parent.name_len]);
        if tag != "from" && tag != "to" { continue; }
        let ns = ooxml::filter_namespace(src,t,nest.names[..3],"");
        if ns[..] != ooxml::drawing_namespace(false) && ns[..] != ooxml::drawing_namespace(true) { continue; }
        let start = parser.pos;
        let len = find(src[start..],"<");
        if len < 0 || !starts_with(src[start+len..],"</") { return SHIFT_DRAWING_INVALID; }
        let n = shift_marker(src[start..start+len],edit);
        if n < 0 { return SHIFT_DRAWING_INVALID; }
        let moved = if n == 0 { edit.start } else { n };
        format(out,src[last..start],moved-1);
        last = start+len;
    }
    out.append(src[last..]);
    return "";
}

fn shift_note_box(raw: const u8[:], edit: AxisShift, out: u8[>..]&) -> bool {
    var index = 0;
    for item in split(raw,',') {
        if index > 0 { out.push(','); }
        if index == (if edit.rows { 2 } else { 0 }) || index == (if edit.rows { 6 } else { 4 }) {
            let n = shift_marker(item,edit);
            if n < 0 { return false; }
            let position = if n == 0 { edit.start } else { n };
            if index > 0 { out.push(' '); }
            format(out,position-1);
        } else { out.append(item); }
        index++;
    }
    return index == 8;
}

fn shift_vml(src: const u8[:], edit: AxisShift, out: u8[>..]&) -> const u8[:] {
    var shapes: xml_dom::Span[>..] = [];
    var nodes: xml_dom::Span[>..] = [];
    let field = if edit.rows { "Row" } else { "Column" };
    if !xml_dom::find_spans_at_depth(src,"shape",2,shapes) { return SHIFT_VML_INVALID; }
    var last = 0;
    for shape in shapes {
        let body = src[shape.start..shape.end];
        if !xml_dom::find_spans_at_depth(body,"ClientData",2,nodes) || nodes.len > 1 { return SHIFT_VML_INVALID; }
        if nodes.len == 0 { continue; }
        let record = nodes[0];
        let client = body[record.start..record.end];
        if xml_dom::get_attr(ooxml::validation_attrs(client),"ObjectType")[..] != "Note" { return STRUCTURE_UNSUPPORTED; }
        if !xml_dom::find_spans_at_depth(client,field,2,nodes) || nodes.len != 1 { return SHIFT_VML_INVALID; }
        let marker = nodes[0];
        let n = shift_marker(client[marker.inner_start..marker.inner_end],edit);
        if n < 0 { return SHIFT_VML_INVALID; }
        if n == 0 {
            out.append(src[last..shape.start]);
            last = shape.end;
            continue;
        }
        if !xml_dom::find_spans_at_depth(client,"Anchor",2,nodes) || nodes.len > 1 { return SHIFT_VML_INVALID; }
        let base = shape.start+record.start;
        if nodes.len == 1 {
            let anchor = nodes[0];
            if anchor.inner_end > marker.inner_start { return SHIFT_VML_INVALID; }
            out.append(src[last..base+anchor.inner_start]);
            if !shift_note_box(client[anchor.inner_start..anchor.inner_end],edit,out) { return SHIFT_VML_INVALID; }
            last = base+anchor.inner_end;
        }
        format(out,src[last..base+marker.inner_start],n-1);
        last = base+marker.inner_end;
    }
    out.append(src[last..]);
    return "";
}
