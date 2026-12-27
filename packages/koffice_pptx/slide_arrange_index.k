// Presentation order and shape z-order use the same sequence of XML ranges.
// An object's public ordinal counts only siblings of its own kind.
namespace slide_arrange;
import std;
import encoding.xml;
import koffice_opc;
import koffice_docx;
import koffice_xml;

const INVALID: const u8[:] = "use.office.presentation_slide_invalid";
const MISSING: const u8[:] = "use.office.node_not_found";
const UNSUPPORTED: const u8[:] = "use.office.mutation_type_unsupported";
const PARENT: const u8[:] = "use.office.mutation_parent_unsupported";
const OBJECT_COPY: const u8[:] = "use.office.presentation_object_copy_unsupported";
const SLIDE_COPY: const u8[:] = "use.office.presentation_slide_copy_unsupported";
const DECK: const u8[:] = "ppt/presentation.xml";

struct Target {
    page: i64 = 0,
    role: i64 = 0,
    ordinal: i64 = 0,
}

struct Item {
    start: i64 = 0,
    end: i64 = 0,
    role: i64 = 0,
}

fn segment(role: i64) -> const u8[:] {
    if role == 1 { return "shape"; }
    if role == 2 { return "picture"; }
    if role == 3 { return "table"; }
    if role == 4 { return "chart"; }
    if role == 5 { return "connector"; }
    if role == 6 { return "group"; }
    return "slide";
}

fn parse_target(path: const u8[:], target: Target&) -> bool {
    if !starts_with(path,"/slide[") { return false; }
    let split_at = find(path[1..],"/")+1;
    if split_at == 0 {
        target.ordinal = ooxml::slide_table_ordinal(path,"/slide[");
        target.page = target.ordinal;
        return target.page > 0;
    }
    target.page = ooxml::slide_table_ordinal(path[..split_at],"/slide[");
    if target.page == 0 { return false; }
    for role in 1..7 {
        let n = ooxml::slide_table_ordinal(path[split_at+1..],str(segment(role),"[")[..]);
        if n > 0 { target.role = role; target.ordinal = n; return true; }
    }
    return false;
}

fn item_index(items: const Item[:], target: Target) -> i64 {
    var n = 0;
    for item,i in items {
        if item.role != target.role { continue; }
        n++;
        if n == target.ordinal { return i; }
    }
    return -1;
}

fn item_path(items: const Item[:], order: const i64[:], index: i64, page: i64, out: u8[>..]&) {
    let role = items[order[index]].role;
    var n = 0;
    for i in (index+1) { if items[order[i]].role == role { n++; } }
    if role > 0 { format(out,"/slide[",page,"]"); }
    format(out,"/",segment(role),"[",n,"]");
}

fn item_role(tag: const u8[:], pages: bool) -> i64 {
    if pages { return if tag == "sldId" { 0 } else { -1 }; }
    if tag == "sp" || tag == "graphicFrame" { return 1; }
    if tag == "pic" { return 2; }
    if tag == "cxnSp" { return 5; }
    if tag == "grpSp" { return 6; }
    return -1;
}

fn read_items(src: const u8[:], pages: bool, items: Item[>..]&, end: i64&) -> bool {
    let depth = if pages { 2 } else { 3 };
    let container = if pages { "sldIdLst" } else { "spTree" };
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var inside = false;
    var pending = false;
    var frame = false;
    loop {
        let t = xml::next_token(parser);
        let level = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        if t.kind == xml::TOK_END_ELEM && inside {
            if level == depth {
                if end == 0 { end = t.name_start-2; }
                inside = false;
            } else if level == depth+1 && pending {
                let i = items.len-1;
                items[i].end = parser.pos;
                if frame {
                    let fragment = src[items[i].start..parser.pos];
                    let data = ooxml::view_first(ooxml::view_first(fragment,"graphic"),"graphicData");
                    if ooxml::view_first(data,"tbl").len > 0 { items[i].role = 3; }
                    else if ooxml::view_first(data,"chart").len > 0 { items[i].role = 4; }
                }
                pending = false;
                frame = false;
            }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        if level+1 != depth && (!inside || level != depth) { continue; }
        let ns = ooxml::filter_namespace(src,t,nest.names[..level],"");
        if ns[..] != markup::PPT_NS && ns[..] != "http://purl.oclc.org/ooxml/presentationml/main" { continue; }
        if level+1 == depth {
            if tag == container && t.kind == xml::TOK_START_ELEM {
                if end != 0 { return false; }
                let parent = nest.names[level-1];
                let name = xml_dom::local_name(src[parent.name_start..parent.name_start+parent.name_len]);
                if name != (if pages { "presentation" } else { "cSld" }) { continue; }
                inside = true;
            }
            continue;
        }
        if tag == "extLst" { end = t.name_start-1; continue; }
        let role = item_role(tag,pages);
        if role < 0 { continue; }
        if end != 0 { return false; }
        pending = t.kind == xml::TOK_START_ELEM;
        frame = pending && tag == "graphicFrame";
        items.push(Item { start:t.name_start-1, end:parser.pos, role:role });
    }
}

fn resolve_slot(items: const Item[:], order: const i64[:], target: Target, src: i64,
                placement: ooxml_rich::BlockPosition, copy: bool, slot: i64&) -> const u8[:] {
    if placement.index < -1 || (placement.index >= 0 && placement.anchor.len > 0) { return "use.cli.invalid_usage"; }
    if placement.anchor.len > 0 {
        var anchor = Target { .. };
        if !parse_target(placement.anchor,anchor) || (anchor.role == 0) != (target.role == 0) { return MISSING; }
        if target.role > 0 && anchor.page != target.page { return PARENT; }
        let at = item_index(items,anchor);
        if at < 0 { return MISSING; }
        if !copy && at == src { slot = src; return ""; }
        slot = at+(if placement.after { 1 } else { 0 })-(if !copy && at > src { 1 } else { 0 });
        return "";
    }
    if placement.index < 0 { slot = if copy { src+1 } else { order.len }; return ""; }
    var count = 0;
    for item,i in order {
        if items[item].role != target.role { continue; }
        if count == placement.index { slot = i; return ""; }
        count++;
    }
    if count != placement.index { return "use.office.position_invalid"; }
    slot = order.len;
    return "";
}
