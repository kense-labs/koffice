// A worksheet owns its relationships. Allocate a private destination for each
// reachable mutable part, retaining the relationship IDs local to each owner.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import koffice_docx;
import .delimited;

const COPY_INVALID: const u8[:] = "use.office.spreadsheet_copy_failed";
const COPY_REL: const u8[:] = "use.office.spreadsheet_copy_relationship_unsupported";
const COPY_LIMIT: const u8[:] = "use.office.package_too_many_parts";
const COPY_FORMULA: const u8[:] = "use.office.spreadsheet_reference_rewrite_failed";
const COPY_SHEET: i64 = 0;
const COPY_TABLE: i64 = 1;
const COPY_NOTES: i64 = 2;
const COPY_VML: i64 = 3;
const COPY_DRAWING: i64 = 4;
const COPY_IMAGE: i64 = 5;
const COPY_CHART: i64 = 6;
const COPY_HYPERLINK: i64 = 7;

struct SheetPartCopy {
    source: i64,
    kind: i64,
    start: i64,
    end: i64,
}

root struct SheetGraph {
    parts: SheetPartCopy[>..] = [],
    names: u8[>..] = [],
    slots: i64[>..] = [],
    next: i64[7] = [1,1,1,1,1,1,1],
}

fn copied_path(graph: const SheetGraph&, index: i64) -> const u8[:] {
    let item = graph.parts[index];
    return graph.names[item.start..item.end];
}

fn register_copy(graph: SheetGraph&, source: i64, kind: i64, path: const u8[:]) {
    graph.slots[source] = graph.parts.len;
    let start = graph.names.len;
    graph.names.append(path);
    graph.parts.push(SheetPartCopy { source: source, kind: kind, start: start, end: graph.names.len });
}

fn linked_kind(owner: i64, kind: const u8[:]) -> i64 {
    if owner == COPY_SHEET {
        if kind == "table" { return COPY_TABLE; }
        if kind == "comments" { return COPY_NOTES; }
        if kind == "vmlDrawing" { return COPY_VML; }
        if kind == "drawing" { return COPY_DRAWING; }
    }
    if owner == COPY_DRAWING && kind == "chart" { return COPY_CHART; }
    if kind == "image" && (owner == COPY_SHEET || owner == COPY_VML || owner == COPY_DRAWING || owner == COPY_CHART) {
        return COPY_IMAGE;
    }
    return -1;
}

fn reserve_linked_part(book: const opc::Book&, graph: SheetGraph&, key: const u8[:], kind: i64) -> i64 {
    let source = opc::index(book,key);
    if source < 0 { return -1; }
    let existing = graph.slots[source];
    if existing >= 0 { return if graph.parts[existing].kind == kind { existing } else { -1 }; }
    let prefixes: const u8[:][7] = ["","xl/tables/table","xl/comments","xl/drawings/vmlDrawing",
        "xl/drawings/drawing","xl/media/image","xl/charts/chart"];
    let dot = rfind(key,".");
    if dot <= rfind(key,"/") || dot+1 == key.len { return -1; }
    let extension = key[dot..];
    if kind == COPY_IMAGE {
        if extension.len > 12 { return -1; }
        for ch in extension[1..] { if !ascii::is_alpha(ch) && !ascii::is_digit(ch) { return -1; } }
        if extension == ".xml" || extension == ".rels" { return -1; }
    } else if extension != (if kind == COPY_VML { ".vml" } else { ".xml" }) { return -1; }
    while graph.next[kind] <= opc::MAX_PARTS+1 {
        let number = graph.next[kind];
        graph.next[kind]++;
        let candidate = str(prefixes[kind],number,extension);
        if opc::index(book,candidate[..]) >= 0 || opc::index(book,ooxml::table_rel_part(candidate[..])[..]) >= 0 { continue; }
        register_copy(graph,source,kind,candidate[..]);
        return graph.parts.len-1;
    }
    return -1;
}

// Match an attribute by its exact XML name. Keep prefixes, extension
// attributes, child nodes and whitespace outside the changed field.
fn copy_attribute(src: const u8[:], key: const u8[:], value: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    let tag = xml::next_token(parser);
    let attrs = src[tag.data_start..tag.data_start+tag.data_len];
    var cursor = 0;
    var field: u8[>..] = [];
    var old: u8[>..] = [];
    while cursor < attrs.len {
        let start = cursor;
        if !xml::next_attr(attrs,cursor,field,old) { break; }
        if field[..] != key { continue; }
        format(out,src[..tag.data_start+start]," ",key,"=\"");
        xml::escape_attr(value,out);
        out.push('"');
        out.append(src[tag.data_start+cursor..]);
        return true;
    }
    return false;
}

struct CopyLink {
    start: i64,
    end: i64,
    kind: i64,
}

root struct CopyLinks {
    items: CopyLink[>..] = [],
    pool: u8[>..] = [],
}

fn copy_link_kind(links: const CopyLinks&, rid: const u8[:]) -> i64 {
    var low = 0;
    var high = links.items.len;
    while low < high {
        let mid = (low+high)/2;
        let item = links.items[mid];
        let diff = compare(rid,links.pool[item.start..item.end]);
        if diff == 0 { return item.kind; }
        if diff < 0 { high = mid; } else { low = mid+1; }
    }
    return -1;
}

// A missing .rels part is legal only if the owner has no relationship
// references. Resolve attribute prefixes in scope rather than assuming "r".
fn copy_references_valid(src: const u8[:], kind: i64, links: CopyLinks&) -> bool {
    sort(links.items[..]) { a,b => compare(links.pool[a.start..a.end],links.pool[b.start..b.end]) < 0 }
    for item,i in links.items {
        if i == 0 { continue; }
        let prior = links.items[i-1];
        if links.pool[item.start..item.end] == links.pool[prior.start..prior.end] { return false; }
    }
    if kind == COPY_IMAGE { return links.items.len == 0; }
    let roots: const u8[:][7] = ["worksheet","table","comments","xml","wsDr","","chartSpace"];
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    loop {
        let token = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,token) { return false; }
        if token.kind == xml::TOK_EOF { return true; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        if depth == 0 && roots[kind] != name { return false; }
        let attrs = src[token.data_start..token.data_start+token.data_len];
        if !contains(attrs,':') { continue; }
        var cursor = 0;
        while xml::next_attr(attrs,cursor,key,value) {
            let split_at = find(key[..],":");
            if split_at < 1 { continue; }
            let field = key[split_at+1..];
            if field != "id" && field != "link" && field != "embed" { continue; }
            let declaration = str("xmlns:",key[..split_at]);
            var parent = depth;
            var tag = token;
            var relation = false;
            loop {
                let scope = src[tag.data_start..tag.data_start+tag.data_len];
                let uri = xml_dom::get_attr(scope,declaration[..],"\x00");
                if uri[..] != "\x00" {
                    relation = uri[..] == opc::R || uri[..] == ooxml::PART_R_STRICT;
                    break;
                }
                if parent == 0 { return false; }
                parent--;
                tag = nest.names[parent];
            }
            if !relation { continue; }
            let actual = copy_link_kind(links,value[..]);
            if actual < 0 || (name == "drawing" && actual != COPY_DRAWING) ||
               (name == "legacyDrawing" && actual != COPY_VML) ||
               (name == "tablePart" && actual != COPY_TABLE) || (name == "chart" && actual != COPY_CHART) ||
               (name == "hyperlink" && actual != COPY_HYPERLINK) ||
               ((name == "blip" || name == "picture") && actual != COPY_IMAGE) { return false; }
        }
    }
}

fn copy_part_links(book: const opc::Book&, stage: opc::Book&, graph: SheetGraph&, index: i64,
                   inspect: bool = false) -> const u8[:] {
    let owner = graph.parts[index];
    let source = opc::name(book,owner.source);
    let key = ooxml::table_rel_part(source);
    var links = CopyLinks { .. };
    if opc::index(book,key[..]) < 0 {
        return if copy_references_valid(opc::read(book,source),owner.kind,links) { "" } else { COPY_INVALID };
    }
    let src = opc::read(book,key[..]);
    var local: u8[>..] = [];
    var ns: u8[>..] = [];
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::root_info(src,local,ns) || local[..] != "Relationships" || ns[..] != opc::REL ||
       !xml_dom::find_spans_at_depth(src,"Relationship",2,spans) { return COPY_INVALID; }
    let root = ooxml_edit::sheet_xml_root(src);
    let scope = src[root.data_start..root.data_start+root.data_len];
    var out: u8[>..] = [];
    var last = 0;
    for span in spans {
        let xml_link = src[span.start..span.end];
        var parser = xml::parser_new(xml_link);
        if ooxml::validation_namespace(xml_link,xml::next_token(parser),scope)[..] != opc::REL { continue; }
        let attrs = ooxml::validation_attrs(xml_link);
        let id = xml_dom::get_attr(attrs,"Id");
        if id.len == 0 { return COPY_INVALID; }
        let start = links.pool.len;
        links.pool.append(id[..]);
        let uri = xml_dom::get_attr(attrs,"Type");
        let split_at = rfind(uri[..],"/");
        if split_at < 0 || (uri[..split_at] != opc::R && uri[..split_at] != ooxml::PART_R_STRICT) { return COPY_REL; }
        let kind = uri[split_at+1..];
        if kind == "pivotTable" { return "use.office.spreadsheet_copy_pivot_unsupported"; }
        let mode = xml_dom::get_attr(attrs,"TargetMode","Internal");
        let target = xml_dom::get_attr(attrs,"Target");
        if mode[..] == "External" {
            if kind != "hyperlink" || !ooxml::hyperlink_uri(target[..]) { return COPY_REL; }
            links.items.push(CopyLink { start: start, end: links.pool.len, kind: COPY_HYPERLINK });
            continue;
        }
        let child = linked_kind(owner.kind,kind);
        if mode[..] != "Internal" || child < 0 { return COPY_REL; }
        links.items.push(CopyLink { start: start, end: links.pool.len, kind: child });
        let path = ooxml::table_rel_target(source,target[..]);
        let slot = reserve_linked_part(book,graph,path[..],child);
        if slot < 0 { return COPY_INVALID; }
        if inspect { continue; }
        let relative = ooxml::part_relative_target(copied_path(graph,index),copied_path(graph,slot));
        out.append(src[last..span.start]);
        if !copy_attribute(xml_link,"Target",relative[..],out) { return COPY_INVALID; }
        last = span.end;
    }
    if !copy_references_valid(opc::read(book,source),owner.kind,links) { return COPY_INVALID; }
    if inspect { return ""; }
    out.append(src[last..]);
    let dest = ooxml::table_rel_part(copied_path(graph,index));
    if stage.parts.len >= opc::MAX_PARTS { return COPY_LIMIT; }
    if !opc::set_part(stage,dest[..],out[..]) { return COPY_INVALID; }
    return "";
}

fn plan_sheet_copy(book: const opc::Book&, stage: opc::Book&, source: const u8[:], target: const u8[:],
                   graph: SheetGraph&) -> const u8[:] {
    graph.slots.resize(book.parts.len,-1);
    let index = opc::index(book,source);
    if index < 0 { return COPY_INVALID; }
    register_copy(graph,index,COPY_SHEET,target);
    var cursor = 0;
    while cursor < graph.parts.len {
        let error = copy_part_links(book,stage,graph,cursor);
        if error.len > 0 { return error; }
        if stage.parts.len+graph.parts.len > opc::MAX_PARTS { return COPY_LIMIT; }
        cursor++;
    }
    return "";
}
