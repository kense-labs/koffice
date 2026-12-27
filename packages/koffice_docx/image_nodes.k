namespace ooxml;
import std;
import json;
import koffice_opc;
import koffice_xml;
import .annotation_parts;

fn picture_selector(selector: const u8[:]) -> bool {
    let key = named_base(selector);
    return sheet_equal(key,"picture") || sheet_equal(key,"image") || sheet_equal(key,"pic") || sheet_equal(key,"img");
}

fn picture_path(path: const u8[:]) -> bool {
    return rfind(path,"/") > 0 && starts_with(path[rfind(path,"/")+1..],"picture[");
}

fn picture_node(path: const u8[:], props: const ViewProperties&, out: u8[>..]&) {
    var info: u8[>..] = [];
    for field in props.fields {
        info.push(if info.len == 0 { '{' } else { ',' });
        format(info,"\"",field.key[..],"\":");
        json::format_string(info,field_value(props,field));
    }
    if info.len > 0 { info.push('}'); }
    append_node_json(out,path,"picture","picture","",0,"",info[..]);
}

fn word_picture_fields(run: const u8[:], props: ViewProperties&, include_empty: bool = true) {
    let meta = view_first(run,"docPr",0);
    view_copy(props,meta,"name","name");
    view_property(props,"alt",view_attr(meta,"descr",view_attr(meta,"title")[..])[..],include_empty);
    view_copy(props,view_first(run,"blip",0),"embed","relationshipId");
    let extent = view_first(run,"extent",0);
    view_pixels(props,extent,"cx","widthPx");
    view_pixels(props,extent,"cy","heightPx");
}

fn image_anchors(src: const u8[:], sheet: bool, anchors: xml_dom::Span[>..]&) -> bool {
    if !sheet { return xml_dom::find_spans_at_depth(src,"pic",4,anchors); }
    var items: xml_dom::Span[>..] = [];
    if !view_children(src,items) { return false; }
    for span in items {
        let item = src[span.start..span.end];
        if view_first(item,"pic").len > 0 { anchors.push(span); }
    }
    return true;
}

fn sheet_picture_fields(anchor: const u8[:], pic: const u8[:], props: ViewProperties&) {
    let meta = view_first(pic,"cNvPr",0);
    view_copy(props,meta,"name","name");
    let alt = view_attr(meta,"descr",view_attr(meta,"title","\x00")[..]);
    if alt[..] != "\x00" { view_property(props,"alt",alt[..],true); }
    view_copy(props,view_first(pic,"blip",0),"embed","relationshipId");
    let ext = view_first(anchor,"ext");
    let size = if ext.len > 0 { ext } else { view_first(view_first(pic,"xfrm",0),"ext") };
    view_pixels(props,size,"cx","widthPx");
    view_pixels(props,size,"cy","heightPx");
    let origin = view_first(anchor,"from");
    if origin.len > 0 {
        let col = conditional_uint(view_leaf(view_first(origin,"col"))[..],16383);
        let row = conditional_uint(view_leaf(view_first(origin,"row"))[..],1048575);
        if col >= 0 && row >= 0 {
            var address: u8[>..] = [];
            col_to_letters(col,address);
            format(address,row+1);
            view_property(props,"anchorCell",address[..]);
        }
    }
}

fn sheet_picture_source(book: const opc::Book&, owner: const u8[:], props: ViewProperties&) {
    view_property(props,"ownerPart",str("/",owner)[..]);
    var rel = HyperlinkRel { .. };
    if read_hyperlink_rel(book,owner,view_value(props,"relationshipId"),rel) && !rel.external && rel.kind[..] == "image" {
        let part = table_rel_target(owner,rel.target[..]);
        if part.len > 0 { view_property(props,"part",str("/",part[..])[..]); }
    }
}

fn picture_nodes(book: const opc::Book&, target: const u8[:], selector: const u8[:], limit: i64,
                 out: u8[>..]&, count: i64&) -> bool {
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD {
        if target.len > 0 { return false; }
        var plan = SelectorPlan { .. };
        var tree = SelectorTree { .. };
        var query = WordQuery { .. };
        if !selector_plan(selector,plan) { return false; }
        word_interest(plan,query);
        var root: u8[>..] = [];
        append_node_json(root,"/","document","document","",0);
        var view = SemanticView { .. };
        return query_word_root(book,root[..],query,tree,plan,limit,out,count,view);
    }
    let sheet = kind == opc::KIND_SPREADSHEET;
    let filters = selector[named_base(selector).len..];
    var owners = SheetList { .. };
    if !annotation_owners(book,owners) { return false; }
    for _,i in owners.items {
        let name = sheet_name(owners,i);
        let part = sheet_part(owners,i);
        if !owner_picture_nodes(book,name,part,sheet,target,filters,limit,out,count) { return false; }
        if target.len > 0 && count > 0 { return true; }
    }
    return target.len == 0;
}

fn owner_picture_nodes(book: const opc::Book&, name: const u8[:], part: const u8[:], sheet: bool,
                       target: const u8[:], filters: const u8[:], limit: i64, out: u8[>..]&, count: i64&) -> bool {
    var owner: u8[>..] = [];
    if sheet {
        let drawing = view_first(opc::read(book,part),"drawing");
        if drawing.len == 0 { return true; }
        var rel = HyperlinkRel { .. };
        if !read_hyperlink_rel(book,part,view_attr(drawing,"id")[..],rel) || rel.kind[..] != "drawing" || rel.external { return false; }
        owner.append(table_rel_target(part,rel.target[..])[..]);
        if owner.len == 0 { return false; }
    } else { owner.append(part); }
    let src = opc::read(book,owner[..]);
    var items: xml_dom::Span[>..] = [];
    if !image_anchors(src,sheet,items) { return false; }
    if target.len == 0 && filters.len == 0 && count >= limit { count += items.len; return true; }
    for item,j in items {
        let path = str("/",name,"/picture[",j+1,"]");
        if target.len > 0 && path[..] != target { continue; }
        let image = src[item.start..item.end];
        var props = ViewProperties { .. };
        view_copy(props,view_first(image,"cNvPr",0),"id","id");
        if sheet {
            sheet_picture_fields(image,view_first(image,"pic"),props);
            sheet_picture_source(book,owner[..],props);
        }
        else { drawing_props(image,"Picture",props); }
        if !slide_node_matches(filters,j+1,path[..],"picture","",props) { continue; }
        if count < limit {
            if out.len > 0 { out.push(','); }
            picture_node(path[..],props,out);
        }
        count++;
        if target.len > 0 { return true; }
    }
    return true;
}
