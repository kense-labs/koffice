// Direct Word hyperlink edits use the paragraph's story as the relationship
// owner. Updating a link leaves its runs, fields and unrelated markup in place.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .hyperlinks;
import .word_links_read;

const WORD_LINK_UNSUPPORTED: const u8[:] = "use.office.hyperlink_owner_unsupported";
const WORD_LINK_MISSING: const u8[:] = "use.office.node_not_found";
const WORD_LINK_XML: const u8[:] = "use.office.xml_edit_invalid";

fn word_story_part(book: const opc::Book&, story: const u8[:]) -> u8[>..] {
    let document = "word/document.xml";
    if story == "/body" { return str(document); }
    let header = starts_with(story,"/header[");
    let prefix = if header { "/header[" } else { "/footer[" };
    let index = parse_one_based_index(story,prefix);
    if index < 1 || str(prefix,index,"]")[..] != story { return str(""); }
    let rels = opc::read(book,"word/_rels/document.xml.rels");
    var cursor = view_cursor(rels);
    var n = 0;
    loop {
        let link = view_next(cursor);
        if link.len == 0 { return str(""); }
        if !ends_with(element_attr(link,"Type")[..],if header { "/header" } else { "/footer" }) { continue; }
        n++;
        if n != index { continue; }
        if element_attr(link,"TargetMode")[..] == "External" { return str(""); }
        return table_rel_target(document,element_attr(link,"Target")[..]);
    }
}

// Resolve exact canonical segments, including paragraphs nested in table cells.
fn word_location(src: const u8[:], story: const u8[:], relative: const u8[:], span: xml_dom::Span&) -> bool {
    var attrs: u8[>..] = [];
    return word_location_with_attrs(src,story,relative,span,attrs,false);
}

fn word_location_with_attrs(src: const u8[:], story: const u8[:], relative: const u8[:], span: xml_dom::Span&,
                            attrs: u8[>..]&, capture: bool = true) -> bool {
    attrs.append(word_story_attrs(src)[..]);
    let root = if story == "/body" { "body" } else if starts_with(story,"/header[") { "hdr" } else { "ftr" };
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,root,if root == "body" { 2 } else { 1 },spans) || spans.len != 1 { return false; }
    span = spans[0];
    if !word_fragment(src[span.start..span.end],attrs[..]) { return false; }
    if relative.len == 0 {
        if !capture { attrs.clear(); }
        return true;
    }
    var parent: u8[..10] = "";
    parent.append(root);
    for segment in split(relative,'/') {
        let tag = named_base(segment);
        if parent[..] == "tbl" {
            if tag != "tr" { return false; }
        } else if parent[..] == "tr" {
            if tag != "tc" { return false; }
        } else if parent[..] == "p" {
            if tag != "hyperlink" { return false; }
        } else if parent[..] == "hyperlink" || (tag != "tbl" && tag != "p") { return false; }
        let index = parse_one_based_index(segment,str(tag,"[")[..]);
        if index <= 0 || segment != str(tag,"[",index,"]")[..] { return false; }
        let start = span.start;
        if !word_children(src[start..span.end],attrs[..],tag,spans) || index > spans.len { return false; }
        span = spans[index-1];
        span.start += start;
        span.end += start;
        span.inner_start += start;
        span.inner_end += start;
        if tag == "tbl" || tag == "tr" || tag == "tc" {
            inherit_word_attrs(attrs,src[span.start..span.end]);
        }
        parent.clear();
        parent.append(tag);
    }
    if !capture { attrs.clear(); }
    return true;
}

fn word_link_attrs(link: const Hyperlink&, prefix: const u8[:], rel: const u8[:], rid: const u8[:], out: u8[>..]&) {
    if link.external { format(out," ",rel,":id=\"",rid,"\""); }
    else { format(out," ",prefix,"anchor=\"",link.target[..],"\""); }
    if link.has_tooltip {
        format(out," ",prefix,"tooltip=\"");
        xml::escape_attr(link.tooltip[..],out);
        out.push('"');
    }
}

fn new_word_link(link: const Hyperlink&, prefix: const u8[:], rel: const u8[:], rid: const u8[:], out: u8[>..]&) {
    format(out,"<",prefix,"hyperlink");
    word_link_attrs(link,prefix,rel,rid,out);
    format(out,"><",prefix,"r><",prefix,"rPr><",prefix,"color ",prefix,"val=\"0563C1\" ",prefix,"themeColor=\"hyperlink\"/>",
           "<",prefix,"u ",prefix,"val=\"single\"/></",prefix,"rPr><",prefix,"t>");
    xml::escape_text(if link.has_display { link.display[..] } else { link.target[..] },out);
    format(out,"</",prefix,"t></",prefix,"r></",prefix,"hyperlink>");
}

fn word_link_display(src: const u8[:], value: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    var written = false;
    var inside = false;
    var copied = 0;
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { break; }
        if inside {
            if t.kind == xml::TOK_START_ELEM || t.kind == xml::TOK_SELF_CLOSE { return false; }
            if t.kind == xml::TOK_END_ELEM {
                copied = xml_dom::find_tag_open(src,before,t.name_start);
                inside = false;
            }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = src[t.name_start..t.name_start+t.name_len];
        if xml_dom::local_name(tag) != "t" { continue; }
        if t.kind == xml::TOK_SELF_CLOSE {
            out.append(src[copied..parser.pos-2]);
            out.push('>');
            if !written { xml::escape_text(value,out); }
            format(out,"</",tag,">");
            copied = parser.pos;
        } else {
            out.append(src[copied..parser.pos]);
            if !written { xml::escape_text(value,out); }
            inside = true;
        }
        written = true;
    }
    if !written || inside { return false; }
    out.append(src[copied..]);
    return true;
}

fn replace_word_link(src: const u8[:], link: const Hyperlink&, rel: const u8[:], rid: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    let tag = xml::next_token(parser);
    let attrs = src[tag.data_start..tag.data_start+tag.data_len];
    out.append(src[..tag.name_start+tag.name_len]);
    var name: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    var copied = 0;
    while xml::next_attr(attrs,pos,name,value) {
        let key = xml_dom::local_name(name[..]);
        if key != "id" && key != "anchor" && key != "tooltip" { out.append(attrs[copied..pos]); }
        copied = pos;
    }
    word_link_attrs(link,xml_dom::tag_prefix(src),rel,rid,out);
    if tag.kind == xml::TOK_SELF_CLOSE { out.append("/>"); return !link.has_display; }
    out.push('>');
    if link.has_display { return word_link_display(src[parser.pos..],link.display[..],out); }
    out.append(src[parser.pos..]);
    return true;
}

fn insert_word_link(src: const u8[:], span: xml_dom::Span, entry: const u8[:], out: u8[>..]&) {
    insert_word_child(src,span,entry,out);
}

fn edit_word_link(book: opc::Book&, target: const u8[:], link: const Hyperlink&, remove: bool, path: u8[>..]&) -> const u8[:] {
    if target == "/" || find(target,"/r[") >= 0 {
        var node: u8[>..] = [];
        if !get_node_json(book,target,0,node) { return WORD_LINK_MISSING; }
        return if remove { "use.office.mutation_type_unsupported" } else { WORD_LINK_UNSUPPORTED };
    }
    let slash = if target.len > 1 { find(target[1..],"/")+1 } else { 0 };
    let story = if slash == 0 { target } else { target[..slash] };
    let relative = if slash == 0 { "" } else { target[slash+1..] };
    let append = target == "/body" && !remove;
    let owner = word_story_part(book,story);
    if owner.len == 0 { return WORD_LINK_MISSING; }
    var src: u8[>..] = [];
    var rel: u8[>..] = [];
    if !remove && link.external {
        let problem = hyperlink_namespace(opc::read(book,owner[..]),"r",hyperlink_rel_ns(book),rel,src);
        if problem.len > 0 { return problem; }
    } else { src.append(opc::read(book,owner[..])); }
    var span = xml_dom::Span { .. };
    if !word_location(src[..],story,relative,span) { return WORD_LINK_MISSING; }
    let selected = src[span.start..span.end];
    let tag = view_tag(selected);
    let existing = tag == "hyperlink";
    if remove && !existing { return "use.office.mutation_type_unsupported"; }
    if !existing && !append && tag != "p" { return WORD_LINK_UNSUPPORTED; }
    let old = if existing { view_attr(selected,"id") } else { str("") };
    var rid: u8[>..] = [];
    if link.external && !remove {
        let issue = ensure_hyperlink_rel(book,owner[..],old[..],"hyperlink",link.target[..],true,rid);
        if issue.len > 0 { return issue; }
    }
    var out: u8[>..] = [];
    if existing {
        out.append(src[..span.start]);
        if !remove && !replace_word_link(selected,link,rel[..],rid[..],out) { return WORD_LINK_XML; }
        out.append(src[span.end..]);
        path.append(target);
    } else {
        let prefix = xml_dom::tag_prefix(selected);
        var entry: u8[>..] = [];
        if append { format(entry,"<",prefix,"p>"); }
        new_word_link(link,prefix,rel[..],rid[..],entry);
        var previous: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(selected,if append { "p" } else { "hyperlink" },2,previous) { return WORD_LINK_XML; }
        if append {
            format(entry,"</",prefix,"p>");
            format(path,target,"/p[",previous.len+1,"]/hyperlink[1]");
            if !xml_dom::find_spans_at_depth(selected,"sectPr",2,previous) { return WORD_LINK_XML; }
            if previous.len > 0 { span.inner_end = span.start+previous[0].start; }
        } else { format(path,target,"/hyperlink[",previous.len+1,"]"); }
        insert_word_link(src[..],span,entry[..],out);
    }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,owner[..],out[..]) { return WORD_LINK_XML; }
    if old.len > 0 { return remove_hyperlink_rel(book,owner[..],old[..]); }
    return "";
}

fn write_word_hyperlink(book: opc::Book&, target: const u8[:], link: const Hyperlink&, remove: bool,
                        path: u8[>..]&) -> const u8[:] {
    path.clear();
    if !remove {
        let error = validate_hyperlink(link);
        if error.len > 0 { return error; }
        if !link.external {
            let invalid = "use.office.hyperlink_location_invalid";
            if link.target.len == 0 || link.target.len > 40 { return invalid; }
            for ch,i in link.target {
                if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_' || (i > 0 && ch >= '0' && ch <= '9') { continue; }
                return invalid;
            }
        }
    }
    // A display edit can fail after allocating a relationship, for example
    // when an existing link contains only a drawing and no editable text.
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    let issue = edit_word_link(staged,target,link,remove,path);
    if issue.len > 0 { path.clear(); return issue; }
    opc::clone_book(staged,book);
    return "";
}
