// Single-cell hyperlinks belong to a materialized cell. Ranges and links to
// missing cells are enumerated separately under the worksheet.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import .hyperlinks;
import .cell_range;
import .validation;
import .named_identity;
import .tables_selector;

struct SheetLink {
    span: xml_dom::Span,
    rect: CellRect,
    cell: xml_dom::Span = xml_dom::Span { .. },
    rel: xml_dom::Span = xml_dom::Span { .. },
    field: i64 = 0,
    rid: i64 = 0,
    end: i64 = 0,
    ordinal: i64 = 0,
    fallback: i64 = 0,
}

root struct SheetLinks {
    group: xml_dom::Span = xml_dom::Span { .. },
    items: SheetLink[>..] = [],
    by_cell: i64[>..] = [],
    order: i64[>..] = [],
    ids: u8[>..] = [],
    count: i64 = 0,
    invalid_ref: bool = false,
}

fn sheet_hyperlink_path(path: const u8[:]) -> bool {
    if !starts_with(path,"/") || path.len < 3 { return false; }
    let slash = find(path[1..],"/")+1;
    if slash <= 1 { return false; }
    let tail = path[slash+1..];
    let second = find(tail,"/");
    let segment = if second < 0 { tail } else { tail[second+1..] };
    if second > 0 && sheet_equal(segment,"hyperlink") { return true; }
    return segment.len >= 12 && sheet_equal(segment[..10],"hyperlink[") && ends_with(segment,"]") &&
           named_digits(segment[10..segment.len-1]);
}

fn sheet_link_path(sheet: const u8[:], item: SheetLink) -> u8[>..] {
    if item.fallback > 0 { return str("/",sheet,"/hyperlink[",item.fallback,"]"); }
    var path = str("/",sheet,"/",rect_ref(item.rect)[..],"/hyperlink");
    if item.ordinal > 1 { format(path,"[",item.ordinal,"]"); }
    return path;
}

fn sheet_link_index(links: const SheetLinks&, sheet: const u8[:], path: const u8[:]) -> i64 {
    for item,i in links.items {
        if sheet_equal(sheet_link_path(sheet,item)[..],path) { return i; }
    }
    return -1;
}

fn sheet_link_start(links: const SheetLinks&, r: i64, c: i64) -> i64 {
    var lo = 0;
    var hi = links.by_cell.len;
    while lo < hi {
        let mid = (lo+hi)/2;
        let rect = links.items[links.by_cell[mid]].rect;
        if rect.top < r || (rect.top == r && rect.left < c) { lo = mid+1; }
        else { hi = mid; }
    }
    return lo;
}

fn read_sheet_links(src: const u8[:], links: SheetLinks&) -> bool {
    if find(src,"hyperlinks") < 0 { return true; }
    var groups: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"hyperlinks",2,groups) { return false; }
    if groups.len == 0 { return true; }
    var parser = xml::parser_new(src);
    var root = xml::next_token(parser);
    while root.kind != xml::TOK_START_ELEM {
        if root.kind == xml::TOK_ERR || root.kind == xml::TOK_EOF { return false; }
        root = xml::next_token(parser);
    }
    let attrs = src[root.data_start..root.data_start+root.data_len];
    let ns = validation_namespace(src,root);
    var spans: xml_dom::Span[>..] = [];
    for g in groups {
        let body = src[g.start..g.end];
        var container = xml::parser_new(body);
        var tag = xml::next_token(container);
        if validation_namespace(body,tag,attrs)[..] != ns[..] { continue; }
        if links.group.end > 0 { return false; }
        links.group = g;
        let scope = body[tag.data_start..tag.data_start+tag.data_len];
        tag.data_start += g.start;
        tag.name_start += g.start;
        let parents: xml::Token[2] = [root,tag];
        if !xml_dom::find_spans_at_depth(body,"hyperlink",2,spans) { return false; }
        for span in spans {
            let fragment = body[span.start..span.end];
            var child = xml::parser_new(fragment);
            let t = xml::next_token(child);
            if validation_namespace(fragment,t,attrs,scope)[..] != ns[..] { continue; }
            let fields = fragment[t.data_start..t.data_start+t.data_len];
            var rect = CellRect { .. };
            let ref = xml_dom::get_attr(fields,"ref");
            if !parse_rect(ref[..],rect) { links.invalid_ref = ref.len > 0; return false; }
            var key: u8[>..] = [];
            let value = sheet_relationship_field(src,parents[..],fields,key);
            let field = links.ids.len;
            links.ids.append(key[..]);
            let rid = links.ids.len;
            links.ids.append(value[..]);
            let absolute = xml_dom::Span { start: g.start+span.start, end: g.start+span.end, inner_start: g.start+span.inner_start,
                                           inner_end: g.start+span.inner_end, depth: 3 };
            if rect.top == rect.bottom && rect.left == rect.right { links.by_cell.push(links.items.len); }
            links.items.push(SheetLink { span: absolute, rect: rect, field: field, rid: rid, end: links.ids.len, .. });
        }
    }
    if links.by_cell.len > 0 {
        sort(links.by_cell[..]) { a,b =>
            let x = links.items[a].rect;
            let y = links.items[b].rect;
            x.top < y.top || (x.top == y.top && (x.left < y.left || (x.left == y.left && a < b)))
        }
        var cells: SheetCellRef[>..] = [];
        if !sheet_cells(src,cells) { return false; }
        for c in cells {
            let r = c.row;
            let x = c.col;
            let start = sheet_link_start(links,r,x);
            var j = start;
            while j < links.by_cell.len {
                let i = links.by_cell[j];
                let rect = links.items[i].rect;
                if rect.top != r || rect.left != x { break; }
                if links.items[i].cell.end > 0 { return false; }
                links.items[i].cell = xml_dom::Span { start: c.start, end: c.end, .. };
                links.items[i].ordinal = j-start+1;
                links.order.push(i);
                j++;
            }
        }
    }
    for i in links.items.len {
        if links.items[i].cell.end > 0 { continue; }
        links.count++;
        links.items[i].fallback = links.count;
        links.order.push(i);
    }
    return true;
}

// Join worksheet links to their relationship records once per sheet, including
// multiple links that share the same ID. Resolving each node independently
// would parse the entire .rels document for every row of a large query.
fn visible_sheet_links(book: const opc::Book&, part: const u8[:], links: SheetLinks&) -> bool {
    if !read_sheet_links(opc::read(book,part),links) { return false; }
    if links.ids.len == 0 { return true; }
    let rels = opc::read(book,table_rel_part(part)[..]);
    if rels.len == 0 { return true; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rels,"Relationship",2,spans) { return false; }
    var order: i64[>..] = [];
    for item,i in links.items { if item.end > item.rid { order.push(i); } }
    sort(order[..]) { a,b =>
        let x = links.items[a];
        let y = links.items[b];
        compare(links.ids[x.rid..x.end],links.ids[y.rid..y.end]) < 0
    }
    for span in spans {
        let rid = xml_dom::get_attr(validation_attrs(rels[span.start..span.end]),"Id");
        var lo = 0;
        var hi = order.len;
        while lo < hi {
            let mid = (lo+hi)/2;
            let item = links.items[order[mid]];
            if compare(links.ids[item.rid..item.end],rid[..]) < 0 { lo = mid+1; } else { hi = mid; }
        }
        while lo < order.len {
            let i = order[lo];
            let item = links.items[i];
            if links.ids[item.rid..item.end] != rid[..] { break; }
            if item.rel.end > 0 { return false; }
            links.items[i].rel = span;
            lo++;
        }
    }
    return true;
}

fn sheet_link_node(book: const opc::Book&, part: const u8[:], sheet: const u8[:], links: const SheetLinks&,
                   i: i64, cell_value: const u8[:], out: u8[>..]&, filters: const u8[:] = "", index: i64 = 1) -> bool {
    let item = links.items[i];
    let attrs = validation_attrs(opc::read(book,part)[item.span.start..item.span.end]);
    let location = xml_dom::get_attr(attrs,"location");
    let rid = if location.len == 0 { links.ids[item.rid..item.end] } else { "" };
    var link = Hyperlink { .. };
    link.display.append(xml_dom::get_attr(attrs,"display")[..]);
    link.tooltip.append(xml_dom::get_attr(attrs,"tooltip")[..]);
    if location.len > 0 {
        link.target.append(location[..]);
        link.external = false;
    } else if rid.len > 0 && item.rel.end > 0 {
        let rels = opc::read(book,table_rel_part(part)[..]);
        let fields = validation_attrs(rels[item.rel.start..item.rel.end]);
        var rel = HyperlinkRel { .. };
        if decode_hyperlink_rel(fields,rel) && rel.kind[..] == "hyperlink" {
            link.external = rel.external;
            if rel.external { link.target.append(rel.target[..]); }
            else {
                let hash = find(rel.target[..],"#");
                let base = if hash < 0 { rel.target[..] } else { rel.target[..hash] };
                link.target.append(table_rel_target(part,base)[..]);
                if hash >= 0 { link.target.append(rel.target[hash..]); }
            }
        }
    }
    let ref = rect_ref(item.rect);
    let path = sheet_link_path(sheet,item);
    let text = if link.display.len > 0 { link.display[..] } else { cell_value };
    let kind = if link.target.len == 0 { "" } else if link.external { "external" } else { "internal" };
    if filters.len > 0 && !hyperlink_matches(path[..],ref[..],text,link,kind,rid,filters,index) { return false; }
    var info: u8[>..] = [];
    format_property(info,"display",link.display[..]);
    format_property(info,"ref",ref[..]);
    format_property(info,"relationshipId",rid);
    format_property(info,"target",link.target[..]);
    format_property(info,"targetKind",kind);
    format_property(info,"tooltip",link.tooltip[..]);
    info.push('}');
    append_node_json(out,path[..],"hyperlink","hyperlink",text,0,"",info[..]);
    return true;
}

fn annotated_cell_node(book: const opc::Book&, part: const u8[:], cell: const u8[:], sheet: const u8[:],
                    cref: const u8[:], value: const u8[:], info: u8[>..]&, links: const SheetLinks&, notes: SheetNotes&, depth: i64,
                    out: u8[>..]&) -> bool {
    if links.by_cell.len == 0 && notes.order.len == 0 { return cell_node(book,cell,sheet,cref,value,info,out); }
    let r,c,ok = formula::parse_a1(cref);
    if !ok { return false; }
    var children: u8[>..] = [];
    let start = sheet_link_start(links,r,c);
    var j = start;
    while j < links.by_cell.len {
        let i = links.by_cell[j];
        let item = links.items[i];
        if item.rect.top != r || item.rect.left != c || item.fallback > 0 { break; }
        if depth > 0 {
            if children.len > 0 { children.push(','); }
            if !sheet_link_node(book,part,sheet,links,i,value,children) { return false; }
        }
        j++;
    }
    var count = j-start;
    if !attach_sheet_notes(book,part,sheet,notes,r*16384+c,depth > 0,children,count) { return false; }
    return cell_node(book,cell,sheet,cref,value,info,out,count,children[..]);
}

fn get_sheet_link(book: const opc::Book&, part: const u8[:], sheet: const u8[:], path: const u8[:],
                  pool: const u8[:], offsets: const i64[:], lengths: const i64[:], out: u8[>..]&) -> bool {
    var links = SheetLinks { .. };
    let src = opc::read(book,part);
    if !visible_sheet_links(book,part,links) { return false; }
    let i = sheet_link_index(links,sheet,path);
    if i < 0 { return false; }
    var value: u8[>..] = [];
    var address: u8[>..] = [];
    let cell = links.items[i].cell;
    if cell.end > 0 && !extract_cell_value(src[cell.start..cell.end],pool,offsets,lengths,value,address,true) { return false; }
    return sheet_link_node(book,part,sheet,links,i,value,out);
}

fn query_sheet_links(book: const opc::Book&, sheets: const SheetList&, scope: const u8[:], filters: const u8[:],
                     limit: i64, out: u8[>..]&, total: i64&, direct: i64) -> bool {
    if !selector_kind(str("hyperlink",filters)[..]) { return false; }
    var pool: u8[>..] = [];
    var offsets: i64[>..] = [];
    var lengths: i64[>..] = [];
    parse_shared_strings(book,pool,offsets,lengths);
    for id in sheets.items.len {
        let sheet = sheet_name(sheets,id);
        if scope.len > 0 && !sheet_equal(sheet,scope) { continue; }
        let part = sheet_part(sheets,id);
        let src = opc::read(book,part);
        var links = SheetLinks { .. };
        if !visible_sheet_links(book,part,links) { return false; }
        for i in links.order {
            let item = links.items[i];
            if (direct == 1 && item.cell.end > 0) || (direct == 2 && item.cell.end == 0) { continue; }
            if filters.len == 0 && total >= limit { total++; continue; }
            var value: u8[>..] = [];
            var address: u8[>..] = [];
            if item.cell.end > 0 && !extract_cell_value(src[item.cell.start..item.cell.end],pool[..],offsets[..],lengths[..],value,address,true) { return false; }
            var node: u8[>..] = [];
            let index = if item.ordinal > 1 { item.ordinal } else { item.fallback };
            if !sheet_link_node(book,part,sheet,links,i,value[..],node,filters,index) { continue; }
            if total < limit {
                if out.len > 0 { out.push(','); }
                out.append(node[..]);
            }
            total++;
        }
    }
    return true;
}
