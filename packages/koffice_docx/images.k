namespace ooxml;
import std;
import json;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .image_format;
import .image_nodes;
import .image_drawing;

fn image_id(src: const u8[:], field: const u8[:]) -> i64 {
    var id = 0;
    var parser = xml::parser_new(src);
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_ERR { return -1; }
        if t.kind == xml::TOK_EOF { break; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]) != field { continue; }
        let value,ok = parse_int(xml_dom::get_attr(src[t.data_start..t.data_start+t.data_len],"id")[..]);
        if ok { id = max(id,value); }
    }
    if id >= 4294967295 { return -1; }
    return id+1;
}

fn add_picture(book: opc::Book&, parent: const u8[:], image: OfficeImage&, path: u8[>..]&, receipt: u8[>..]&,
               declared: const u8[:] = "") -> const u8[:] {
    if !prepare_image(image) || (declared.len > 0 && declared != image.format[..]) { return IMAGE_INVALID; }
    let kind = opc::detect_kind(book);
    if (image.x >= 0 || image.y >= 0) && (kind != opc::KIND_PRESENTATION || image.x < 0 || image.y < 0) {
        return IMAGE_INVALID;
    }
    let word = kind == opc::KIND_WORD;
    let sheet = kind == opc::KIND_SPREADSHEET;
    var strict = false;
    if !part_dialect(book,kind,strict) { return PART_DIALECT; }
    var media = CreatedPart { .. };
    var anchor = CellRect { .. };
    if word { media.owner.append("word/document.xml"); }
    else {
        let slash = rfind(parent,"/");
        if sheet && (slash < 1 || contains(parent[slash+1..],':') || !parse_rect(parent[slash+1..],anchor)) { return IMAGE_PARENT; }
        let error = add_part_owner(book,kind,if sheet { parent[..slash] } else { parent },strict,media);
        if error.len > 0 { return if error == PART_PARENT { IMAGE_PARENT } else { error }; }
    }
    let owner = media.owner[..];
    let src = opc::read(book,owner);
    let id = image_id(src,if word { "docPr" } else { "cNvPr" });
    if id <= 0 { return IMAGE_INVALID; }
    if image.name.len == 0 { format(image.name,"Picture ",id); }
    if !word {
        var items: xml_dom::Span[>..] = [];
        if !image_anchors(src,sheet,items) { return IMAGE_INVALID; }
        format(path,media.parent[..],"/picture[",items.len+1,"]");
    }
    let base = if word { "word/media/image" } else if sheet { "xl/media/image" } else { "ppt/media/image" };
    let error = create_annotation_part(book,owner,"image",base,str(".",image.format[..])[..],str("image/",image.format[..])[..],
                                        image.data[..],media.part,media.rid,true);
    if error.len > 0 { return error; }
    let entry = image_drawing(kind,image,strict,id,media.rid[..],anchor);
    if word {
        let issue = insert_word_image(book,parent,entry[..],path);
        if issue.len > 0 { return issue; }
    } else if !annotation_append(book,owner,if sheet { "wsDr" } else { "spTree" },if sheet { 1 } else { 3 },entry[..]) {
        return IMAGE_INVALID;
    }
    receipt.append("{\"path\":");
    json::format_string(receipt,path[..]);
    receipt.append(",\"part\":");
    json::format_string(receipt,str("/",media.part[..])[..]);
    receipt.append(",\"parent\":");
    json::format_string(receipt,parent);
    receipt.append(",\"ownerPart\":");
    json::format_string(receipt,str("/",owner)[..]);
    format(receipt,",\"relationshipId\":\"",media.rid[..],"\",\"format\":\"",image.format[..],
        "\",\"widthPx\":",image.width,",\"heightPx\":",image.height,"}");
    return "";
}

fn insert_word_image(book: opc::Book&, parent: const u8[:], run: const u8[:], path: u8[>..]&) -> const u8[:] {
    if parent != "/body" && !starts_with(parent,"/body/") { return IMAGE_PARENT; }
    let key = "word/document.xml";
    let src = opc::read(book,key);
    var span = xml_dom::Span { .. };
    if !word_location(src,"/body",if parent == "/body" { "" } else { parent[6..] },span) { return ANNOTATION_MISSING; }
    let target = src[span.start..span.end];
    let tag = view_tag(target);
    if tag != "p" && tag != "body" && tag != "tc" { return IMAGE_PARENT; }
    let p = xml_dom::tag_prefix(target);
    var cursor = view_cursor(target);
    var count = 0;
    var at = -1;
    loop {
        let start = cursor.pos;
        let child = view_next(cursor);
        if child.len == 0 { break; }
        let kind = view_tag(child);
        if tag == "p" {
            if kind == "r" && view_first(child,"commentReference").len == 0 { count++; }
            if kind == "hyperlink" {
                var runs: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(child,"r",2,runs) { return IMAGE_INVALID; }
                count += runs.len;
            }
        } else if kind == "p" { count++; }
        else if tag == "body" && kind == "sectPr" {
            at = span.start+start;
            break;
        }
    }
    var out: u8[>..] = [];
    var entry: u8[>..] = [];
    if tag == "p" {
        format(path,parent,"/r[",count+1,"]");
        entry.append(run);
    } else {
        format(path,parent,"/p[",count+1,"]/r[1]");
        format(entry,"<",p,"p>",run,"</",p,"p>");
    }
    if at >= 0 { format(out,src[..at],entry[..],src[at..]); }
    else { insert_word_link(src,span,entry[..],out); }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,key,out[..]) { return IMAGE_INVALID; }
    return "";
}

fn word_image_span(src: const u8[:], target: const u8[:], span: xml_dom::Span&) -> bool {
    if !starts_with(target,"/body/") { return false; }
    let slash = rfind(target,"/");
    let run = parse_one_based_index(target[slash+1..],"r[");
    if slash <= 6 || run <= 0 { return false; }
    var para = xml_dom::Span { .. };
    if !word_location(src,"/body",target[6..slash],para) { return false; }
    let node = src[para.start..para.end];
    if view_tag(node) != "p" { return false; }
    var children: xml_dom::Span[>..] = [];
    if !view_children(node,children) { return false; }
    var index = 0;
    for item in children {
        let child = node[item.start..item.end];
        if view_tag(child) == "hyperlink" {
            var runs: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(child,"r",2,runs) { return false; }
            index += runs.len;
            continue;
        }
        if view_tag(child) != "r" || view_first(child,"commentReference").len > 0 { continue; }
        index++;
        if index != run { continue; }
        span.start = para.start+item.start;
        span.end = para.start+item.end;
        return view_first(child,"blip",0).len > 0;
    }
    return false;
}

fn remove_picture(book: opc::Book&, target: const u8[:], handled: bool&) -> const u8[:] {
    let kind = opc::detect_kind(book);
    let sheet = kind == opc::KIND_SPREADSHEET;
    var owner: u8[>..] = [];
    var span = xml_dom::Span { .. };
    if kind == opc::KIND_WORD {
        owner.append("word/document.xml");
        if !word_image_span(opc::read(book,owner[..]),target,span) { return ""; }
    } else {
        let slash = rfind(target,"/");
        if slash <= 0 { return ANNOTATION_MISSING; }
        let index = parse_one_based_index(target[slash+1..],"picture[");
        var root: u8[>..] = [];
        var part: u8[>..] = [];
        if index <= 0 || !comment_owner(book,kind,target[..slash],root,part) || root[..] != target[..slash] { return ANNOTATION_MISSING; }
        if sheet { owner.append(view_related_part(book,part[..],"/drawing")[..]); }
        else { owner.append(part[..]); }
        var items: xml_dom::Span[>..] = [];
        if owner.len == 0 || !image_anchors(opc::read(book,owner[..]),sheet,items) || index > items.len { return ANNOTATION_MISSING; }
        span = items[index-1];
    }
    handled = true;
    let source = opc::read(book,owner[..]);
    let blip = view_first(source[span.start..span.end],"blip",0);
    let rid = view_attr(blip,"embed");
    var rel = HyperlinkRel { .. };
    if !read_hyperlink_rel(book,owner[..],rid[..],rel) || rel.external || rel.kind[..] != "image" { return IMAGE_INVALID; }
    let media = table_rel_target(owner[..],rel.target[..]);
    if !annotation_replace(book,owner[..],span,"") { return IMAGE_INVALID; }
    let edited = opc::read(book,owner[..]);
    var parser = xml::parser_new(edited);
    loop {
        let tag = xml::next_token(parser);
        if tag.kind == xml::TOK_EOF { break; }
        if tag.kind == xml::TOK_ERR { return IMAGE_INVALID; }
        if tag.kind != xml::TOK_SELF_CLOSE && tag.kind != xml::TOK_START_ELEM { continue; }
        let item = edited[tag.name_start-1..parser.pos];
        if view_attr(item,"embed")[..] == rid[..] || view_attr(item,"id")[..] == rid[..] { return ""; }
    }
    return if annotation_unlink(book,owner[..],rid[..],media[..]) { "" } else { IMAGE_INVALID };
}
