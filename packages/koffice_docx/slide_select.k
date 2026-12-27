// Query and direct access share the presentation reader. Index only one
// page's nodes at a time, retaining a root when a selector addresses it.
namespace ooxml;
import std;
import koffice_opc;
import koffice_xml;
import .selector_nodes;
import .slide_tables_nodes;
import .slide_objects;
import .comment_nodes;

fn query_presentation(book: const opc::Book&, selector: const u8[:], limit: i64, out: u8[>..]&, total: i64&) -> bool {
    var slides = SheetList { .. };
    var plan = SelectorPlan { .. };
    if !list_slides(book,slides) || !selector_plan(selector,plan) { return false; }
    var tree = SelectorTree { .. };
    var first = 0;
    var pages = false;
    var root = false;
    for term in plan.chain {
        if sheet_equal(trim(drawing_base(plan.text[term.start..term.end])),"presentation") { root = true; }
        else { pages = true; }
    }
    if root {
        var doc: u8[>..] = [];
        if !get_presentation_tree(book,slides,0,doc) || !selector_index(doc[..],tree) { return false; }
        selector_collect(doc[..],tree,plan,limit,out,total);
        first = 1;
    }
    if !pages { return true; }
    for page in slides.items.len {
        var src: u8[>..] = [];
        var text: u8[>..] = [];
        selector_reset(tree,first);
        if !slide_tree_node(book,slides,page,127,src,text) || !selector_index(src[..],tree,first-1) { return false; }
        tree.nodes[first].last = if page+1 == slides.items.len { 1 } else { 0 };
        selector_collect(src[..],tree,plan,limit,out,total,first);
    }
    return true;
}

fn presentation_extras(book: const opc::Book&, owner: const u8[:], path: const u8[:], depth: i64,
                       out: u8[>..]&, count: i64&) -> bool {
    let comments = view_related_part(book,owner,"/comments");
    if comments.len > 0 {
        let src = opc::read(book,comments[..]);
        let authors = opc::read(book,view_related_part(book,"ppt/presentation.xml","/commentAuthors")[..]);
        var names: xml_dom::Span[>..] = [];
        var entries: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"cm",2,entries) ||
           (authors.len > 0 && !xml_dom::find_spans_at_depth(authors,"cmAuthor",2,names)) { return false; }
        count += entries.len;
        if depth > 0 {
            for item,i in entries {
                var props = ViewProperties { .. };
                view_property(props,"part",comments[..]);
                view_property(props,"ownerPart",owner);
                var text: u8[>..] = [];
                if !comment_properties(opc::KIND_PRESENTATION,src[item.start..item.end],props,text,authors,names[..]) { return false; }
                slide_node(out,str(path,"/comment[",i+1,"]")[..],"comment","comment",text[..],0,"",props);
            }
        }
    }
    let notes = view_related_part(book,owner,"/notesSlide");
    if notes.len == 0 { return true; }
    count++;
    if depth > 0 {
        let src = opc::read(book,notes[..]);
        let shapes = view_first(src,"spTree",0);
        var text: u8[>..] = [];
        if !xml_dom::validate(src) || (shapes.len > 0 && !drawing_text(shapes,text)) { return false; }
        var props = ViewProperties { .. };
        view_property(props,"part",notes[..]);
        slide_node(out,str(path,"/notes")[..],"notes","notes",text[..],0,"",props);
    }
    return true;
}

fn placeholder_type(raw: const u8[:]) -> const u8[:] {
    if sheet_equal(raw,"centerTitle") { return "ctrTitle"; }
    if sheet_equal(raw,"slideNum") { return "sldNum"; }
    return raw;
}

// Virtual selectors accept unsigned decimal positions, including +1 and
// 01. Existing nodes and edit paths still require their canonical spelling.
fn virtual_position(raw: const u8[:]) -> i64 {
    let digits = if starts_with(raw,"+") { raw[1..] } else { raw };
    if !named_digits(digits) { return 0; }
    let n,ok = parse_int(digits);
    return if ok && n > 0 { n } else { 0 };
}

fn selected_drawing(book: const opc::Book&, slides: const SheetList&, path: const u8[:],
                    depth: i64, out: u8[>..]&) -> bool {
    if !starts_with(path,"/slide[") { return false; }
    let split_at = find(path[1..],"/")+1;
    let number = slide_table_ordinal(path[..split_at],"/slide[");
    if number <= 0 || number > slides.items.len { return false; }
    var src: u8[>..] = [];
    var text: u8[>..] = [];
    var tree = SelectorTree { .. };
    if !slide_tree_node(book,slides,number-1,127,src,text) || !selector_index(src[..],tree) { return false; }
    let alias = starts_with(path[split_at..],"/placeholder[") && ends_with(path,"]");
    let key = if alias { path[split_at+13..path.len-1] } else { "" };
    let col = rfind(path,"/col[");
    var placeholders = 0;
    for node,i in tree.nodes {
        if col > 0 && selector_get(tree,i,"path") == path[..col] && selector_tag(tree,i,"table") {
            if !ends_with(path,"]") { return false; }
            let position = virtual_position(path[col+5..path.len-1]);
            let widths = selector_get(tree,i,"columnWidthsEmu",true);
            return slide_column_value(widths,path,position,out);
        }
        if alias {
            if !selector_tag(tree,i,"placeholder") { continue; }
            placeholders++;
            let n = virtual_position(key);
            if n > 0 {
                if n != placeholders { continue; }
            } else if !sheet_equal(placeholder_type(key),placeholder_type(selector_get(tree,i,"placeholderType",true))) {
                continue;
            }
        } else if selector_get(tree,i,"path") != path { continue; }
        // Copy original JSON segments, dropping only descendants below depth.
        var last = node.start;
        var j = i;
        while j < node.after {
            let child = tree.nodes[j];
            if child.children > 0 && child.depth == node.depth+depth {
                out.append(src[last..child.children]);
                last = child.tail;
                j = child.after;
            } else { j++; }
        }
        out.append(src[last..node.end]);
        return true;
    }
    return false;
}
