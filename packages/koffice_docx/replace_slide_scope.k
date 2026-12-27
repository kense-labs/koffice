// Resolve the requested semantic node to one original XML interval. Never
// broaden an unrecognized or absent descendant to its parent.
namespace ooxml_edit;
import std;
import koffice_xml;
import koffice_opc;
import .semantic;
import .slide_select;

const SLIDE_SCOPE_MISSING: const u8[:] = "use.office.node_not_found";
const SLIDE_SCOPE_UNSUPPORTED: const u8[:] = "use.office.text_scope_unsupported";

fn slide_text_parts(book: const opc::Book&, path: const u8[:], parts: i64[>..]&) -> const u8[:] {
    if path == "/" {
        for entry,i in book.parts {
            if entry.deleted { continue; }
            let key = opc::name(book,i);
            if ends_with(key,".xml") && (starts_with(key,"ppt/slides/slide") ||
                                        starts_with(key,"ppt/notesSlides/notesSlide")) { parts.push(i); }
        }
        sort(parts[..]) { a,b => compare(opc::name(book,a),opc::name(book,b)) < 0 }
        return "";
    }
    if ends_with(path,"/") || find(path,"//") >= 0 { return SLIDE_SCOPE_MISSING; }
    let end = find(path[1..],"/")+1;
    let index = ooxml::slide_table_ordinal(if end > 0 { path[..end] } else { path },"/slide[");
    var slides = ooxml::SheetList { .. };
    if index < 1 || !ooxml::list_slides(book,slides) || index > slides.items.len { return SLIDE_SCOPE_MISSING; }
    // A virtual selector can resolve to a node without being an editable
    // XML path. Check that it exists before reporting an unsupported scope.
    let placeholder = rfind(path,"/placeholder[");
    if placeholder > 0 || find(path,"/col[") >= 0 || find(path,"/chart[") >= 0 ||
       find(path,"/connector[") >= 0 || find(path,"/hyperlink[") >= 0 || find(path,"/comment[") >= 0 {
        var node: u8[>..] = [];
        if !ooxml::get_node_json(book,path,0,node) { return SLIDE_SCOPE_MISSING; }
        if placeholder > 0 && ends_with(path,"]") {
            let key = path[placeholder+13..path.len-1];
            if ooxml::virtual_position(key) == 0 { return "use.office.path_invalid"; }
            return "use.office.mutation_path_unsupported";
        }
        return SLIDE_SCOPE_UNSUPPORTED;
    }
    let key = ooxml::sheet_part(slides,index-1);
    let part = if end > 0 && path[end..] == "/notes" {
        opc::index(book,ooxml::view_related_part(book,key,"/notesSlide")[..])
    } else { opc::index(book,key) };
    if part < 0 { return SLIDE_SCOPE_MISSING; }
    parts.push(part);
    return "";
}

fn select_slide_child(src: const u8[:], scope: xml_dom::Span&, tag: const u8[:], index: i64) -> bool {
    let parent = src[scope.start..scope.end];
    var children: xml_dom::Span[>..] = [];
    if !ooxml::view_children(parent,children) { return false; }
    var seen = 0;
    for pos in children {
        let child = parent[pos.start..pos.end];
        let name = ooxml::view_tag(child);
        if name != tag && !(tag == "r" && name == "fld") { continue; }
        if tag == "graphicFrame" && ooxml::slide_frame_table(child).len == 0 { continue; }
        seen++;
        if seen == index {
            scope.end = scope.start+pos.end;
            scope.start += pos.start;
            return true;
        }
    }
    return false;
}

fn slide_text_scope(src: const u8[:], path: const u8[:], scope: xml_dom::Span&) -> const u8[:] {
    scope.end = src.len;
    if path == "/" || ends_with(path,"/notes") && find(path[1..],"/")+1 == path.len-6 { return ""; }
    var trees: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"spTree",3,trees) || trees.len != 1 { return SLIDE_SCOPE_MISSING; }
    scope = trees[0];
    let slash = find(path[1..],"/")+1;
    if slash == 0 { return ""; }
    for segment in split(path[slash+1..],'/') {
        let base = ooxml::named_base(segment);
        let prefix = str(base,"[");
        let pos = ooxml::slide_table_ordinal(segment,prefix[..]);
        if pos == 0 { return SLIDE_SCOPE_MISSING; }
        let parent = ooxml::view_tag(src[scope.start..scope.end]);
        if parent == "spTree" || parent == "grpSp" {
            let tag = if base == "shape" { "sp" } else if base == "group" { "grpSp" }
                      else if base == "table" { "graphicFrame" } else if base == "picture" { "pic" } else { "" };
            if tag.len == 0 || !select_slide_child(src,scope,tag,pos) { return SLIDE_SCOPE_MISSING; }
            if base == "picture" { return SLIDE_SCOPE_UNSUPPORTED; }
            if base == "table" && (!select_slide_child(src,scope,"graphic",1) ||
                !select_slide_child(src,scope,"graphicData",1) || !select_slide_child(src,scope,"tbl",1)) {
                return SLIDE_SCOPE_MISSING;
            }
        } else if (parent == "tbl" && base == "tr") || (parent == "tr" && base == "tc") {
            if !select_slide_child(src,scope,base,pos) { return SLIDE_SCOPE_MISSING; }
        } else if (parent == "sp" || parent == "tc") && base == "paragraph" {
            if !select_slide_child(src,scope,"txBody",1) || !select_slide_child(src,scope,"p",pos) { return SLIDE_SCOPE_MISSING; }
        } else if parent == "p" && base == "run" {
            if !select_slide_child(src,scope,"r",pos) { return SLIDE_SCOPE_MISSING; }
        } else { return SLIDE_SCOPE_MISSING; }
    }
    return "";
}
