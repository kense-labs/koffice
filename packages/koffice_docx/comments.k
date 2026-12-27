namespace ooxml;
import std;
import encoding.xml;
import text.unicode;
import koffice_formula;
import koffice_xml;
import koffice_opc;
import .comment_nodes;
import .comment_word;
import .comment_sheet;
import .comment_slide;

root struct CommentEdit {
    author: u8[>..] = [],
    text: u8[>..] = [],
    initials: u8[>..] = [],
    positioned: bool = false,
    x: i64 = 0,
    y: i64 = 0,
}

fn comment_value(value: const u8[:], limit: i64, body: bool = false) -> bool {
    if value.len == 0 || value.len > limit || trim(value) != value { return false; }
    var at = 0;
    var cp: u32 = 0;
    var width = 0;
    while at < value.len {
        if !unicode::decode_rune(value,at,cp,width) { return false; }
        if cp < 32 && !(body && (cp == 9 || cp == 10)) { return false; }
        if (cp >= 127 && cp <= 159) || cp == 65534 || cp == 65535 { return false; }
        if (at == 0 || at+width == value.len) && (cp == 160 || cp == 5760 || (cp >= 8192 && cp <= 8202) ||
           cp == 8232 || cp == 8233 || cp == 8239 || cp == 8287 || cp == 12288) { return false; }
        at += width;
    }
    return true;
}

fn check_comment(kind: i64, add: bool, edit: const CommentEdit&) -> const u8[:] {
    if (add || edit.author.len > 0) && !comment_value(edit.author[..],255) { return "use.office.comment_author_invalid"; }
    if (add || edit.text.len > 0) && !comment_value(edit.text[..],32768,true) { return "use.office.comment_text_invalid"; }
    if edit.initials.len > 0 {
        if !comment_value(edit.initials[..],32) { return "use.office.comment_initials_invalid"; }
        if kind == opc::KIND_SPREADSHEET { return "use.office.comment_initials_unsupported"; }
    }
    if edit.positioned && kind != opc::KIND_PRESENTATION { return "use.office.comment_position_unsupported"; }
    if !edit.positioned && edit.author.len+edit.text.len+edit.initials.len == 0 { return "use.office.comment_update_empty"; }
    return "";
}

fn comment_owner(book: const opc::Book&, kind: i64, target: const u8[:], root: u8[>..]&, owner: u8[>..]&) -> bool {
    if kind == opc::KIND_WORD {
        root.append("/comments");
        owner.append("word/document.xml");
        return true;
    }
    if target.len < 2 || target[0] != '/' { return false; }
    let end = find(target[1..],"/")+1;
    let name = if end == 0 { target[1..] } else { target[1..end] };
    var owners = SheetList { .. };
    if !annotation_owners(book,owners) { return false; }
    for _,i in owners.items {
        let label = sheet_name(owners,i);
        if !sheet_equal(name,label) { continue; }
        owner.append(sheet_part(owners,i));
        format(root,"/",label);
        return true;
    }
    return false;
}

fn new_comment_part(book: opc::Book&, kind: i64, owner: const u8[:], key: u8[>..]&, rid: u8[>..]&) -> const u8[:] {
    let word = kind == opc::KIND_WORD;
    let sheet = kind == opc::KIND_SPREADSHEET;
    let base = if word { "word/comments" } else if sheet { "xl/comments" } else { "ppt/comments/comment" };
    let markup = if word { "wordprocessingml" } else if sheet { "spreadsheetml" } else { "presentationml" };
    let src = opc::read(book,owner);
    var root: u8[>..] = [];
    var ns: u8[>..] = [];
    if !xml_dom::root_info(src,root,ns) { return ANNOTATION_INVALID; }
    var data: u8[>..] = [];
    if word { format(data,"<w:comments xmlns:w=\"",ns[..],"\"/>"); }
    else if sheet { format(data,"<comments xmlns=\"",ns[..],"\"><authors/><commentList/></comments>"); }
    else { format(data,"<p:cmLst xmlns:p=\"",ns[..],"\"/>"); }
    return create_annotation_part(book,owner,"comments",base,".xml",str(markup,".comments")[..],data[..],key,rid);
}

fn edit_comment(book: opc::Book&, cmd: const u8[:], target: const u8[:], edit: const CommentEdit&,
                path: u8[>..]&) -> const u8[:] {
    let kind = opc::detect_kind(book);
    let add = cmd == "add";
    let remove = cmd == "remove";
    let word = kind == opc::KIND_WORD;
    let sheet = kind == opc::KIND_SPREADSHEET;
    if !remove {
        let error = check_comment(kind,add,edit);
        if error.len > 0 { return error; }
    }
    var root: u8[>..] = [];
    var owner: u8[>..] = [];
    if !comment_owner(book,kind,target,root,owner) { return ANNOTATION_MISSING; }
    var address: u8[>..] = [];
    if sheet {
        let end = if add { target.len } else { rfind(target,"/") };
        if end <= root.len+1 { return ANNOTATION_PARENT; }
        let raw = target[root.len+1..end];
        var rect = CellRect { .. };
        if contains(raw,':') || !parse_rect(raw,rect) { return ANNOTATION_PARENT; }
        address.append(rect_ref(rect)[..]);
    }
    if !word && !sheet && add && target != root[..] { return ANNOTATION_PARENT; }
    var key: u8[>..] = [];
    var rid: u8[>..] = [];
    if !annotation_part(book,owner[..],"comments",key,rid) { return ANNOTATION_LINK; }
    if key.len == 0 {
        if !add { return ANNOTATION_MISSING; }
        let error = new_comment_part(book,kind,owner[..],key,rid);
        if error.len > 0 { return error; }
    }
    var items: xml_dom::Span[>..] = [];
    let src = opc::read(book,key[..]);
    if !xml_dom::find_spans_at_depth(src,if word || sheet { "comment" } else { "cm" },
                                     if sheet { 3 } else { 2 },items) { return ANNOTATION_INVALID; }
    var index = items.len;
    if sheet {
        for span,i in items {
            if sheet_equal(view_attr(src[span.start..span.end],"ref")[..],address[..]) {
                if add { return "use.office.comment_exists"; }
                index = i;
                break;
            }
        }
        format(path,root[..],"/",address[..],"/comment");
    } else {
        if !add { index = parse_one_based_index(target[rfind(target,"/")+1..],"comment[")-1; }
        format(path,root[..],"/comment[",index+1,"]");
    }
    if !add && (index < 0 || index >= items.len || !sheet_equal(path[..],target)) { return ANNOTATION_MISSING; }
    if remove {
        if word {
            let id = view_attr(src[items[index].start..items[index].end],"id");
            if id.len == 0 || !remove_word_anchors(book,id[..]) { return ANNOTATION_INVALID; }
        } else if sheet {
            let error = sheet_comment_note(book,owner[..],address[..],true);
            if error.len > 0 { return error; }
        }
        let ok = if items.len == 1 { annotation_unlink(book,owner[..],rid[..],key[..]) }
                 else { annotation_replace(book,key[..],items[index],"") };
        return if ok { "" } else { ANNOTATION_INVALID };
    }
    if word { return write_word_comment(book,key[..],target,items[..],index,edit); }
    if sheet { return write_sheet_comment(book,owner[..],key[..],address[..],index,add,edit); }
    return write_slide_comment(book,key[..],index,add,edit);
}

// Replace only the supplied attributes, retaining extension attributes and
// original namespace declarations on the edited element.
fn comment_start(element: const u8[:], values: const ViewProperties&, out: u8[>..]&) {
    var parser = xml::parser_new(element);
    let token = xml::next_token(parser);
    let attrs = element[token.data_start..token.data_start+token.data_len];
    out.append(element[..token.name_start+token.name_len]);
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        if view_value(values,key[..]).len > 0 { continue; }
        format(out," ",key[..],"=\"");
        xml::escape_attr(value[..],out);
        out.push('"');
    }
    for field in values.fields {
        format(out," ",field.key[..],"=\"");
        xml::escape_attr(field_value(values,field),out);
        out.push('"');
    }
}

fn comment_patch(src: const u8[:], span: xml_dom::Span, props: const ViewProperties&,
                 body: const u8[:], out: u8[>..]&) {
    let element = src[span.start..span.end];
    comment_start(element,props,out);
    if span.end == span.inner_end { out.append("/>"); return; }
    out.push('>');
    out.append(if body.len > 0 { body } else { src[span.inner_start..span.inner_end] });
    out.append(src[span.inner_end..span.end]);
}

fn update_note_text(book: opc::Book&, key: const u8[:], span: xml_dom::Span, attrs: const ViewProperties&,
                    value: const u8[:]) -> const u8[:] {
    let src = opc::read(book,key);
    var body: u8[>..] = [];
    if value.len > 0 && !word_link_display(src[span.inner_start..span.inner_end],value,body) { return ANNOTATION_INVALID; }
    var entry: u8[>..] = [];
    comment_patch(src,span,attrs,body[..],entry);
    if !annotation_replace(book,key,span,entry[..]) { return ANNOTATION_INVALID; }
    return "";
}
