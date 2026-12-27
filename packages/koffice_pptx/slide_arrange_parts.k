namespace slide_arrange;
import std;
import encoding.xml;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .slide_arrange_index;
import .slide_save;
import .slide_arrange_related;
import .slide_clipboard;

fn can_copy(src: const u8[:], shape: bool) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var ids = 0;
    loop {
        let t = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF { return !shape || ids == 1; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        if shape && (name == "ph" || name == "extLst" || name == "creationId") { return false; }
        let attrs = src[t.data_start..t.data_start+t.data_len];
        if name == "cNvPr" {
            if shape && xml_dom::get_attr(attrs,"id").len == 0 { return false; }
            ids++;
        }
        var pos = 0;
        while xml::next_attr(attrs,pos,key,value) {
            if ends_with(key[..],":id") || ends_with(key[..],":embed") || ends_with(key[..],":link") { return false; }
        }
    }
}

fn copy_shape(src: const u8[:], shape: const u8[:], out: u8[>..]&) -> const u8[:] {
    if ooxml::view_tag(shape) != "sp" || !can_copy(shape,true) { return OBJECT_COPY; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"spTree",3,spans) || spans.len != 1 { return INVALID; }
    let tree = src[spans[0].start..spans[0].end];
    let next = slide_save::next_id(tree,"cNvPr",1);
    if next < 1 { return "use.office.presentation_object_identity_exhausted"; }
    if !xml_dom::find_spans_at_depth(shape,"cNvPr",3,spans) || spans.len != 1 { return OBJECT_COPY; }
    let span = spans[0];
    var props = ooxml::ViewProperties { .. };
    ooxml::view_property(props,"id",str(next)[..]);
    ooxml::view_property(props,"name",str("Aster Copy ",next)[..]);
    out.append(shape[..span.start]);
    ooxml::comment_patch(shape,span,props,"",out);
    out.append(shape[span.end..]);
    return "";
}

fn copy_page(book: const opc::Book&, stage: opc::Book&, slides: const ooxml::SheetList&, page: i64,
             entry: const u8[:], out: u8[>..]&, related: bool, clipboard: const u8[:]) -> const u8[:] {
    if clipboard.len == 0 {
        return copy_page_parts(book,stage,slides,ooxml::sheet_part(slides,page-1),entry,out,related);
    }
    var clip = opc::Book { .. };
    // The private selection is an archive of related parts, not a whole presentation.
    if !opc::open_archive(clipboard,clip,opc::MAX_FILE,opc::MAX_INFLATED) ||
       !shared_slide_resources(clip,stage) { return SLIDE_COPY; }
    return copy_page_parts(clip,stage,slides,opc::name(clip,0),entry,out,true);
}

fn copy_page_parts(book: const opc::Book&, stage: opc::Book&, slides: const ooxml::SheetList&, source: const u8[:],
                   entry: const u8[:], out: u8[>..]&, related: bool) -> const u8[:] {
    let data = opc::read(book,source);
    let links = opc::read(book,ooxml::table_rel_part(source)[..]);
    var spans: xml_dom::Span[>..] = [];
    if !starts_with(source,"ppt/slides/") || rfind(source,"/") != "ppt/slides".len ||
       !xml_dom::find_spans_at_depth(links,"Relationship",2,spans) || (!related &&
       (spans.len != 1 || !can_copy(data,false))) { return SLIDE_COPY; }
    var layout: u8[>..] = [];
    var layout_id: u8[>..] = [];
    if !ooxml::annotation_part(book,source,"slideLayout",layout,layout_id) || layout.len == 0 { return SLIDE_COPY; }
    var strict = false;
    if !ooxml::part_dialect(stage,opc::KIND_PRESENTATION,strict) { return INVALID; }
    var maximum = 255;
    for item in slides.items {
        let id,valid = parse_int(slides.pool[item.id_off..item.id_off+item.id_len]);
        if !valid || id < 1 { return INVALID; }
        maximum = max(maximum,id);
    }
    if maximum >= 2147483647 { return "use.office.presentation_slide_limit"; }
    var number = 1;
    while opc::index(stage,str("ppt/slides/slide",number,".xml")[..]) >= 0 ||
          opc::index(stage,str("ppt/slides/_rels/slide",number,".xml.rels")[..]) >= 0 { number++; }
    let dest = str("ppt/slides/slide",number,".xml");
    var rid: u8[>..] = [];
    var position = 0;
    let issue = ooxml::add_owned_part(stage,DECK,dest[..],"slide","presentationml.slide",data,strict,rid,position);
    if issue.len > 0 { return issue; }
    if !opc::set_part(stage,ooxml::table_rel_part(dest[..])[..],links) { return INVALID; }
    if related && !copy_slide_edges(book,stage,source,dest[..]) { return SLIDE_COPY; }
    // The source may scope its XML namespace declarations to this element.
    var props = ooxml::ViewProperties { .. };
    let attrs = ooxml::validation_attrs(entry);
    var key: u8[>..] = [];
    var field: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    while xml::next_attr(attrs,pos,key,value) {
        if ends_with(key[..],":id") {
            if field.len != 0 { return SLIDE_COPY; }
            field.append(key[..]);
        }
    }
    if field.len == 0 || field.len > 64 || !xml_dom::find_spans_at_depth(entry,"sldId",1,spans) || spans.len != 1 ||
       spans[0].inner_start != spans[0].inner_end { return SLIDE_COPY; }
    ooxml::view_property(props,"id",str(maximum+1)[..]);
    ooxml::view_property(props,field[..],rid[..]);
    ooxml::comment_patch(entry,spans[0],props,"",out);
    return "";
}

fn remove_page(stage: opc::Book&, part: const u8[:], entry: const u8[:]) -> const u8[:] {
    var key: u8[>..] = [];
    var rid: u8[>..] = [];
    if !ooxml::annotation_part(stage,part,"comments",key,rid) { return INVALID; }
    if key.len > 0 && !ooxml::annotation_unlink(stage,part,rid[..],key[..]) { return INVALID; }
    let fields = ooxml::validation_attrs(entry);
    var pos = 0;
    var name: u8[>..] = [];
    var value: u8[>..] = [];
    rid.clear();
    while xml::next_attr(fields,pos,name,value) {
        if ends_with(name[..],":id") {
            if rid.len > 0 { return INVALID; }
            rid.append(value[..]);
        }
    }
    if rid.len == 0 || !ooxml::annotation_unlink(stage,DECK,rid[..],part) { return INVALID; }
    // A retained slide part is still the target of another page or a note.
    if opc::index(stage,part) >= 0 { return "use.office.batch_validation_failed"; }
    return "";
}

fn remove_shape_links(stage: opc::Book&, owner: const u8[:], shape: const u8[:]) -> const u8[:] {
    var parser = xml::parser_new(shape);
    var key: u8[>..] = [];
    var id: u8[>..] = [];
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF { return ""; }
        if t.kind == xml::TOK_ERR { return INVALID; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(shape[t.name_start..t.name_start+t.name_len]);
        if name != "hlinkClick" && name != "hlinkHover" && name != "hlinkMouseOver" { continue; }
        let attrs = shape[t.data_start..t.data_start+t.data_len];
        var pos = 0;
        while xml::next_attr(attrs,pos,key,id) {
            if !ends_with(key[..],":id") { continue; }
            let error = ooxml::remove_hyperlink_rel(stage,owner,id[..]);
            if error.len > 0 { return error; }
        }
    }
}
