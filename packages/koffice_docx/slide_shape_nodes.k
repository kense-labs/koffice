// A shape has its own ordinal even when its semantic type is placeholder.
// Shape and table text share DrawingML paragraph and run formatting.
namespace ooxml;
import std;
import koffice_opc;
import koffice_xml;

fn slide_run_node(src: const u8[:], path: const u8[:], value: const u8[:], out: u8[>..]&) {
    var style = ViewProperties { .. };
    drawing_run_properties(view_first(src,"rPr"),style);
    slide_node(out,path,"run","run",value,0,"",style);
}

fn slide_paragraph_node(source: const u8[:], target: const u8[:], depth: i64, text: u8[>..]&, children: u8[>..]&) -> bool {
    let offset = text.len;
    var runs: u8[>..] = [];
    var count = 0;
    var cursor = view_cursor(source);
    loop {
        let run = view_next(cursor);
        if run.len == 0 { break; }
        if view_tag(run) != "r" && view_tag(run) != "fld" { continue; }
        var value: u8[>..] = [];
        if !xml_dom::extract_t_text(run,value) { return false; }
        text.append(value[..]);
        count++;
        if depth >= 1 { slide_run_node(run,str(target,"/run[",count,"]")[..],value[..],runs); }
    }
    if depth >= 0 {
        var props = ViewProperties { .. };
        let p = view_first(source,"pPr");
        view_copy(props,p,"algn","alignment");
        view_copy(props,p,"lvl","level");
        if count == 0 { drawing_run_properties(view_first(source,"endParaRPr"),props); }
        slide_node(children,target,"paragraph","paragraph",text[offset..],count,runs[..],props);
    }
    return true;
}

// A show-jump action (for example "next slide") has no relationship.
// Read the action as metadata only, keeping the hyperlink writer strict.
fn shape_click_node(book: const opc::Book&, slides: const SheetList&, page: i64, span: xml_dom::Span,
                    path: const u8[:], out: u8[>..]&) -> bool {
    var item = SlideClick { .. };
    let resolved = load_slide_link(book,slides,page,span,item);
    if item.click.end == 0 { return false; }
    if resolved {
        if out.len > 0 { out.push(','); }
        slide_link_node(path,item,out);
        return true;
    }
    var props = ViewProperties { .. };
    view_property(props,"action",item.action[..]);
    view_property(props,"tooltip",item.tooltip[..]);
    view_property(props,"relationshipId",item.rid[..]);
    slide_node(out,str(path,"/hyperlink")[..],"hyperlink","hyperlink","",0,"",props);
    return true;
}

fn slide_shape_node(book: const opc::Book&, slides: const SheetList&, page: i64, span: xml_dom::Span,
                    number: i64, depth: i64, filters: const u8[:], placeholders: bool,
                    limit: i64, total: i64&, out: u8[>..]&, text: u8[>..]&, target: const u8[:] = "") -> bool {
    let src = opc::read(book,sheet_part(slides,page));
    let shape = src[span.start..span.end];
    let placeholder = view_first(shape,"ph",0).len > 0;
    if placeholders && !placeholder { return true; }
    let path = if target.len > 0 { str(target) } else { str("/slide[",page+1,"]/shape[",number,"]") };
    var children: u8[>..] = [];
    let meta = view_first(shape,"cNvPr",0);
    let click = view_first(meta,"hlinkClick").len > 0;
    let paragraphs = slide_cell_body(shape,path[..],depth,text,children);
    if paragraphs < 0 { return false; }
    if depth > 0 && click && !shape_click_node(book,slides,page,span,path[..],children) { return false; }
    if depth < 0 { return true; }
    var props = ViewProperties { .. };
    drawing_props(shape,if placeholder { "Placeholder" } else { "Shape" },props);
    view_copy(props,meta,"id","id");
    let kind = if placeholder { "placeholder" } else { "shape" };
    if !slide_node_matches(filters,number,path[..],kind,text[..],props) { return true; }
    total++;
    if total <= limit {
        let count = paragraphs + (if click { 1 } else { 0 });
        slide_node(out,path[..],"shape",kind,text[..],count,children[..],props);
    }
    return true;
}

fn get_drawing_text(src: const u8[:], path: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    if ends_with(path,"/") || find(path,"//") >= 0 { return false; }
    var scope = xml_dom::Span { .. };
    if ooxml_edit::slide_text_scope(src,path,scope).len > 0 { return false; }
    let item = src[scope.start..scope.end];
    var text: u8[>..] = [];
    if view_tag(item) == "p" { return slide_paragraph_node(item,path,depth,text,out); }
    if !xml_dom::extract_t_text(item,text) { return false; }
    slide_run_node(item,path,text[..],out);
    return true;
}

fn get_slide_shape(book: const opc::Book&, slides: const SheetList&, path: const u8[:], depth: i64,
                   out: u8[>..]&) -> bool {
    if ends_with(path,"/") || find(path,"//") >= 0 { return false; }
    let para = find(path,"/paragraph[");
    let owner = if para > 0 { path[..para] } else { path };
    let page,number = slide_shape_indices(owner);
    if page == 0 || page > slides.items.len { return false; }
    let src = opc::read(book,sheet_part(slides,page-1));
    var text: u8[>..] = [];
    if para > 0 { return get_drawing_text(src,path,depth,out); }
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sp",4,shapes) || number > shapes.len { return false; }
    let span = shapes[number-1];
    if ends_with(path,"/hyperlink") {
        return shape_click_node(book,slides,page-1,span,path[..path.len-10],out);
    }
    var total = 0;
    return slide_shape_node(book,slides,page-1,span,number,depth,"",false,1,total,out,text);
}
