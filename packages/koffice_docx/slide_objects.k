// Traverse sibling objects in paint order, keeping independent ordinals for
// each object kind and each group. Offsets remain absolute for link lookups.
namespace ooxml;
import std;
import koffice_opc;
import koffice_xml;
import .slide_shape_nodes;
import .slide_tables;

struct DrawingRequest {
    target: const u8[:] = "",
    kind: const u8[:] = "",
    filters: const u8[:] = "",
    scope: const u8[:] = "",
    limit: i64 = 1,
}

fn drawing_base(suffix: const u8[:]) -> const u8[:] {
    var n = 0;
    while n < suffix.len && suffix[n] != '[' && suffix[n] != ':' { n++; }
    return suffix[..n];
}

fn drawing_selector(selector: const u8[:]) -> bool {
    let split_at = selector_separator(selector,0,'>');
    if split_at < 0 { return false; }
    let suffix = if split_at < selector.len { trim(selector[split_at+1..]) } else { selector };
    let key = drawing_base(suffix);
    return sheet_equal(key,"chart") || sheet_equal(key,"group") || sheet_equal(key,"connector") ||
           sheet_equal(key,"shape") || sheet_equal(key,"placeholder");
}

fn drawing_kind(fragment: const u8[:]) -> i64 {
    let tag = view_tag(fragment);
    if tag == "sp" { return 0; }
    if tag == "pic" { return 1; }
    if tag == "cxnSp" { return 3; }
    if tag == "grpSp" { return 4; }
    if tag != "graphicFrame" { return -1; }
    let data = view_first(view_first(fragment,"graphic"),"graphicData");
    if view_first(data,"tbl").len > 0 { return 5; }
    if view_first(data,"chart").len > 0 { return 2; }
    return 0;
}

fn drawing_root(src: const u8[:], root: xml_dom::Span&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"spTree",3,spans) || spans.len != 1 { return false; }
    root = spans[0];
    return true;
}

// The annotated view suppresses blank paragraphs. Semantic text instead
// retains paragraph breaks and the tabs between empty cells in a table.
recursive fn grouped_text(fragment: const u8[:], text: u8[>..]&) -> bool {
    let start = text.len;
    var cursor = view_cursor(fragment);
    loop {
        let member = view_next(cursor);
        if member.len == 0 { return true; }
        let role = drawing_kind(member);
        if role != 0 && role != 4 && role != 5 { continue; }
        let before = text.len;
        if before > start { text.push('\n'); }
        let content = text.len;
        if role == 4 {
            if !grouped_text(member,text) { return false; }
        } else {
            var ignored: u8[>..] = [];
            if role == 5 {
                var size = 0;
                let table = SlideTablePath { .. };
                if !slide_table_nodes(member,table,-1,"",0,size,ignored,text) { return false; }
            } else if slide_cell_body(member,"",-1,text,ignored) < 0 { return false; }
        }
        if content == text.len && before > start { text.pop(); }
    }
}

recursive fn drawing_nodes(book: const opc::Book&, slides: const SheetList&, page: i64,
                           root: xml_dom::Span, parent: const u8[:], depth: i64, request: DrawingRequest,
                           total: i64&, out: u8[>..]&, text: u8[>..]&) -> bool {
    if parent.len > 4050 { return false; }
    let src = opc::read(book,sheet_part(slides,page));
    let group = view_tag(src[root.start..root.end]) == "grpSp";
    let selecting = request.kind.len > 0 || request.target.len > 0;
    let scope = request.scope.len == 0 || sheet_equal(request.scope,if group { "group" } else { "slide" });
    let placeholder = sheet_equal(request.kind,"placeholder");
    let tags: const u8[:][6] = ["shape","picture","chart","connector","group","table"];
    let labels: const u8[:][6] = ["Shape","Picture","Chart","Connector","Group","Table"];
    var counts: i64[6] = [0,0,0,0,0,0];
    var cursor = view_cursor(src[root.start..root.end]);
    loop {
        let fragment = view_next(cursor);
        if fragment.len == 0 { break; }
        let end = root.start+cursor.pos;
        let span = xml_dom::Span { start:end-fragment.len,end:end,.. };
        let role = drawing_kind(fragment);
        if role < 0 { continue; }
        counts[role]++;
        let n = counts[role];
        let tag = tags[role];
        var path: u8[..4096] = "";
        format(path,parent,"/",tag,"[",n,"]");
        var expand = false;
        let matches = if request.target.len > 0 { path[..] == request.target }
                      else { scope && (sheet_equal(request.kind,tag) || (placeholder && role == 0)) };
        if !selecting || matches {
            var value: u8[>..] = [];
            let limit = if selecting { request.limit } else { 2147483647 };
            if role == 0 {
                if !slide_shape_node(book,slides,page,span,n,depth,request.filters,placeholder,
                                     limit,total,out,value,path[..]) { return false; }
                if depth < 0 { total++; }
            } else if role == 5 {
                let table = SlideTablePath { slide:page+1, table:n, .. };
                if !slide_table_nodes(fragment,table,depth,"",limit,total,out,value,path[..]) { return false; }
                if depth < 0 { total++; }
            } else {
                var child_count = 0;
                if role == 4 {
                    var members = view_cursor(fragment);
                    loop {
                        let member = view_next(members);
                        if member.len == 0 { break; }
                        if drawing_kind(member) >= 0 { child_count++; }
                    }
                    if !grouped_text(fragment,value) { return false; }
                }
                var props = ViewProperties { .. };
                drawing_props(fragment,labels[role],props);
                view_copy(props,view_first(fragment,"cNvPr",0),"id","id");
                if slide_node_matches(request.filters,n,path[..],tag,value[..],props) {
                    total++;
                    if total <= limit && depth >= 0 {
                        slide_node(out,path[..],tag,tag,value[..],child_count,"",props);
                        expand = child_count > 0 && depth > 0;
                    }
                }
            }
            if !selecting && !group && value.len > 0 {
                if text.len > 0 { text.push('\n'); }
                text.append(value[..]);
            }
        }
        if expand {
            // Stream children into the same array so no child tree is copied per level.
            out[out.len-1] = ',';
            out.append("\"children\":[");
            let tree = DrawingRequest { .. };
            var size = 0;
            if !drawing_nodes(book,slides,page,span,path[..],depth-1,tree,size,out,text) { return false; }
            out.append("]}");
        }
        if selecting && role == 4 && !sheet_equal(request.scope,"slide") &&
           (request.target.len == 0 || starts_with(request.target,str(path[..],"/")[..])) {
            if !drawing_nodes(book,slides,page,span,path[..],depth,request,total,out,text) { return false; }
        }
    }
    return true;
}

fn get_drawing_node(book: const opc::Book&, slides: const SheetList&, path: const u8[:], depth: i64,
                    out: u8[>..]&) -> bool {
    if !starts_with(path,"/slide[") { return false; }
    let slash = find(path[1..],"/")+1;
    let page = slide_table_ordinal(path[..slash],"/slide[");
    if page < 1 || page > slides.items.len { return false; }
    let canonical = str(path);
    let request = DrawingRequest { target:canonical[..], .. };
    var root = xml_dom::Span { .. };
    var text: u8[>..] = [];
    var total = 0;
    return drawing_root(opc::read(book,sheet_part(slides,page-1)),root) &&
           drawing_nodes(book,slides,page-1,root,canonical[..slash],depth,request,total,out,text) && total == 1;
}

fn query_drawing_nodes(book: const opc::Book&, slides: const SheetList&, selector: const u8[:],
                       limit: i64, out: u8[>..]&, total: i64&) -> bool {
    let split_at = selector_separator(selector,0,'>');
    let scope = if split_at < selector.len { trim(selector[..split_at]) } else { "" };
    let suffix = if split_at < selector.len { trim(selector[split_at+1..]) } else { selector };
    let kind = drawing_base(suffix);
    let request = DrawingRequest { kind:kind, filters:suffix[kind.len..], scope:scope, limit:limit, .. };
    for page in slides.items.len {
        var root = xml_dom::Span { .. };
        var text: u8[>..] = [];
        let parent = str("/slide[",page+1,"]");
        if !drawing_root(opc::read(book,sheet_part(slides,page)),root) ||
           !drawing_nodes(book,slides,page,root,parent[..],0,request,total,out,text) { return false; }
    }
    return true;
}
