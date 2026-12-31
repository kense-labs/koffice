// DOCX paragraph reviews. Keep original runs and unrelated OPC parts intact.
// The last paragraph of each comment identifies its thread in commentsExtended.
namespace docx_review;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .writer;
import .word_tables;
import .word_inline;

const MAIN: const u8[:] = "word/document.xml";
const NOTES: const u8[:] = "word/comments.xml";
const EXT: const u8[:] = "word/commentsExtended.xml";
const TYPES: const u8[:] = "[Content_Types].xml";
const RELS: const u8[:] = "word/_rels/document.xml.rels";
const W14: const u8[:] = "http://schemas.microsoft.com/office/word/2010/wordml";
const W15: const u8[:] = "http://schemas.microsoft.com/office/word/2012/wordml";
const EXT_REL: const u8[:] = "http://schemas.microsoft.com/office/2011/relationships/commentsExtended";

struct Note {
    id: i64 = -1,
    pid: u8[..8] = "",
    parent: u8[..8] = "",
    span: xml_dom::Span = xml_dom::Span { .. },
    para: i64 = -1,
    anchor: i64 = 0,
    done: bool = false,
}

fn attrs(src: const u8[:]) -> const u8[:] {
    var p = xml::parser_new(src);
    let t = xml::next_token(p);
    return src[t.data_start..t.data_start + t.data_len];
}

fn read_notes(book: const opc::Book&, notes: Note[>..]&) -> bool {
    let src = opc::read(book, NOTES);
    if src.len == 0 { return opc::index(book, NOTES) < 0; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "comment", 2, spans) { return false; }
    var pars: xml_dom::Span[>..] = [];
    for sp in spans {
        let frag = src[sp.start..sp.end];
        let id, ok = parse_int(xml_dom::get_attr(attrs(frag), "w:id")[..]);
        if !ok || id < 0 || id > 2147483647 { return false; }
        var note = Note { id: id, span: sp, .. };
        if !xml_dom::find_spans_at_depth(frag, "p", 2, pars) { return false; }
        if pars.len > 0 {
            note.para = sp.start + pars[pars.len - 1].start;
            let pid = xml_dom::get_attr(attrs(src[note.para..]), "w14:paraId");
            if pid.len == 8 { note.pid.append(pid[..]); }
        }
        for prev in notes {
            if prev.id == id || (note.pid.len > 0 && note.pid[..] == prev.pid[..]) { return false; }
        }
        notes.push(note);
    }
    let ext = opc::read(book, EXT);
    if ext.len == 0 { return opc::index(book, EXT) < 0; }
    if !xml_dom::find_spans_at_depth(ext, "commentEx", 2, spans) { return false; }
    for sp in spans {
        let a = attrs(ext[sp.start..sp.end]);
        let pid = xml_dom::get_attr(a, "w15:paraId");
        if pid.len != 8 { continue; }
        let parent = xml_dom::get_attr(a, "w15:paraIdParent");
        let done = xml_dom::get_attr(a, "w15:done");
        for i in notes.len {
            if notes[i].pid[..] == pid[..] {
                if parent.len == 8 { notes[i].parent.append(parent[..]); }
                notes[i].done = done[..] == "1" || done[..] == "true";
                break;
            }
        }
    }
    return true;
}

fn bounded(src: const u8[:], limit: i64) -> const u8[:] {
    var n = min(src.len, limit);
    while n > 0 && n < src.len && (src[n] & 192) == 128 { n--; }
    return src[..n];
}

fn load(book: const opc::Book&, doc: writer::WriterDocument&) -> bool {
    var notes: Note[>..] = [];
    if !read_notes(book, notes) { return false; }
    let src = opc::read(book, NOTES);
    let main = opc::read(book, MAIN);
    var pars: xml_dom::Span[>..] = [];
    if !ooxml::word_body_spans(main, "p", pars) { return false; }
    for sp, i in pars {
        let frag = main[sp.start..sp.end];
        var parser = xml::parser_new(frag);
        loop {
            let t = xml::next_token(parser);
            if t.kind == xml::TOK_EOF { break; }
            if t.kind == xml::TOK_ERR { return false; }
            if t.kind != xml::TOK_SELF_CLOSE && t.kind != xml::TOK_START_ELEM { continue; }
            let tag = xml_dom::local_name(frag[t.name_start..t.name_start + t.name_len]);
            if tag != "commentRangeStart" && tag != "commentReference" { continue; }
            let id, valid = parse_int(xml_dom::get_attr(frag[t.data_start..t.data_start+t.data_len], "w:id")[..]);
            if !valid { continue; }
            for j in notes.len {
                if notes[j].id == id && notes[j].anchor == 0 { notes[j].anchor = i + 1; }
            }
        }
    }
    var comments: writer::CommentItem[>..] = [];
    var replies: writer::CommentReply[>..] = [];
    for n, i in notes {
        let frag = src[n.span.start..n.span.end];
        let author = xml_dom::get_attr(attrs(frag), "w:author");
        var text: u8[>..] = [];
        if !xml_dom::extract_t_text(frag, text) { return false; }
        var root_idx = i;
        for _ in notes.len {
            if notes[root_idx].parent.len == 0 { break; }
            let prev = root_idx;
            for j in notes.len {
                if notes[j].pid[..] == notes[prev].parent[..] { root_idx = j; break; }
            }
            if root_idx == prev { break; }
        }
        if root_idx == i {
            var c = writer::CommentItem { id: n.id, resolved: n.done, .. };
            c.author.append(bounded(author[..], 64));
            c.text.append(bounded(text[..], 256));
            if n.anchor > 0 { c.anchor_path.append(str("/body/p[", n.anchor, "]")[..]); }
            comments.push(c);
        } else {
            var r = writer::CommentReply { comment_id: notes[root_idx].id, .. };
            r.author.append(bounded(author[..], 64));
            r.text.append(bounded(text[..], 256));
            replies.push(r);
        }
    }
    doc.comments.clear();
    doc.replies.clear();
    for c in comments { doc.comments.push(c); }
    for r in replies { doc.replies.push(r); }
    return true;
}

fn insert(book: opc::Book&, key: const u8[:], tag: const u8[:], child: const u8[:]) -> bool {
    let src = opc::read(book, key);
    var roots: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, tag, 1, roots) || roots.len != 1 { return false; }
    let r = roots[0];
    var out: u8[>..] = [];
    if r.inner_end == r.end {
        var p = xml::parser_new(src[r.start..r.end]);
        let t = xml::next_token(p);
        let begin = r.start + t.name_start;
        format(out, src[..r.end - 2], ">", child, "</", src[begin..begin+t.name_len], ">", src[r.end..]);
    } else {
        format(out, src[..r.inner_end], child, src[r.inner_end..]);
    }
    return xml_dom::validate(out[..]) && opc::set_part(book, key, out[..]);
}

fn register_part(book: opc::Book&, ext: bool) -> bool {
    let key = if ext { EXT } else { NOTES };
    let kind = if ext { "wordprocessingml.commentsExtended" } else { "wordprocessingml.comments" };
    let rel_type = if ext { str(EXT_REL) } else { str(opc::R, "/comments") };
    let full = str("/", key);
    let types = opc::read(book, TYPES);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(types, "Override", 2, spans) { return false; }
    var listed = false;
    for sp in spans {
        let a = attrs(types[sp.start..sp.end]);
        if xml_dom::get_attr(a, "PartName")[..] != full[..] { continue; }
        let expected = str("application/vnd.openxmlformats-officedocument.", kind, "+xml");
        if listed || xml_dom::get_attr(a, "ContentType")[..] != expected[..] { return false; }
        listed = true;
    }
    if !listed && !insert(book, TYPES, "Types", opc::override(key, kind)[..]) { return false; }
    if opc::index(book, RELS) < 0 && !opc::set_part(book, RELS, opc::relations("")[..]) { return false; }
    let rels = opc::read(book, RELS);
    if !xml_dom::find_spans_at_depth(rels, "Relationship", 2, spans) { return false; }
    var rid = 1;
    var linked = false;
    for sp in spans {
        let a = attrs(rels[sp.start..sp.end]);
        let value = xml_dom::get_attr(a, "Id");
        if starts_with(value[..], "rId") {
            let id, ok = parse_int(value[3..]);
            if ok && id >= rid && id < 2147483647 { rid = id + 1; }
        }
        if xml_dom::get_attr(a, "Type")[..] != rel_type[..] { continue; }
        let target = xml_dom::get_attr(a, "Target");
        if linked || xml_dom::get_attr(a, "TargetMode")[..] == "External" ||
            (target[..] != key[5..] && target[..] != full[..]) { return false; }
        linked = true;
    }
    if linked { return true; }
    let rel = str("<Relationship Id=\"rId", rid, "\" Type=\"", rel_type[..], "\" Target=\"", key[5..], "\"/>");
    return insert(book, RELS, "Relationships", rel[..]);
}

fn anchor(book: opc::Book&, paragraph: i64, id: i64) -> bool {
    let src = opc::read(book, MAIN);
    var pars: xml_dom::Span[>..] = [];
    if !ooxml::word_body_spans(src, "p", pars) || paragraph < 1 || paragraph > pars.len { return false; }
    let p = pars[paragraph - 1];
    let fragment = src[p.start..p.end];
    var bindings = ooxml::word_story_attrs(src);
    if !ooxml::word_fragment(fragment,bindings[..]) { return false; }
    let decl = ooxml_rich::word_declaration(fragment,bindings[..]);
    let start = str("<w:commentRangeStart",decl[..]," w:id=\"",id,"\"/>");
    let end = str("<w:commentRangeEnd",decl[..]," w:id=\"",id,"\"/><w:r",decl[..],">",
        "<w:rPr><w:rStyle w:val=\"CommentReference\"/></w:rPr><w:commentReference w:id=\"",id,"\"/></w:r>");
    var out: u8[>..] = [];
    if p.end == p.inner_end {
        format(out, src[..p.end - 2], ">", start[..], end[..], "</",xml_dom::tag_prefix(fragment),"p>", src[p.end..]);
    } else {
        var props: xml_dom::Span[>..] = [];
        ooxml::inherit_word_attrs(bindings,fragment);
        if !ooxml::word_children(fragment,bindings[..],"pPr",props) { return false; }
        let at = if props.len == 0 { p.inner_start } else { p.start + props[0].end };
        format(out, src[..at], start[..], src[at..p.inner_end], end[..], src[p.inner_end..]);
    }
    return xml_dom::validate(out[..]) && opc::set_part(book, MAIN, out[..]);
}

fn available(notes: const Note[:], is_reply: bool) -> i64 {
    var next = if is_reply { 2147483647 } else { 1 };
    if !is_reply {
        for n in notes { if n.parent.len == 0 { next = max(next, n.id + 1); } }
    }
    loop {
        if next <= 0 || next > 2147483647 { return -1; }
        var taken = false;
        for n in notes { if next == n.id { taken = true; break; } }
        if !taken { return next; }
        next += if is_reply { -1 } else { 1 };
    }
}

fn next_id(book: const opc::Book&) -> i64 {
    var notes: Note[>..] = [];
    if !read_notes(book, notes) { return -1; }
    return available(notes[..], false);
}

fn new_pid(book: const opc::Book&) -> u8[>..] {
    let digits = "0123456789ABCDEF";
    let src = opc::read(book, NOTES);
    let ext = opc::read(book, EXT);
    var n = 1;
    loop {
        var out: u8[>..] = [];
        for i in 8 { out.push(digits[(n >> (28 - 4 * i)) & 15]); }
        if find(src, out[..]) < 0 && find(ext, out[..]) < 0 { return out; }
        n++;
    }
}

fn metadata(book: opc::Book&, pid: const u8[:], parent: const u8[:], resolved: bool) -> bool {
    let src = opc::read(book, EXT);
    let done = if resolved { "1" } else { "0" };
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "commentEx", 2, spans) { return false; }
    for sp in spans {
        let frag = src[sp.start..sp.end];
        let a = attrs(frag);
        if xml_dom::get_attr(a, "w15:paraId")[..] != pid { continue; }
        var parser = xml::parser_new(frag);
        let t = xml::next_token(parser);
        var pos = 0;
        var k: u8[>..] = [];
        var v: u8[>..] = [];
        var begin = sp.start + t.data_start + a.len;
        var end = begin;
        loop {
            let prev = pos;
            if !xml::next_attr(a, pos, k, v) { break; }
            if k[..] == "w15:done" {
                begin = sp.start + t.data_start + prev;
                end = sp.start + t.data_start + pos;
                break;
            }
        }
        let updated = str(src[..begin], " w15:done=\"", done, "\"", src[end..]);
        return opc::set_part(book, EXT, updated[..]);
    }
    var item = str("<w15:commentEx xmlns:w15=\"", W15, "\" w15:paraId=\"", pid, "\" w15:done=\"", done, "\"");
    if parent.len > 0 { format(item, " w15:paraIdParent=\"", parent, "\""); }
    item.append("/>");
    return insert(book, EXT, "commentsEx", item[..]);
}

fn valid(src: const u8[:], limit: i64) -> bool {
    return src.len > 0 && src.len <= limit && xml_dom::valid_text(src);
}

// Build on a temporary package; a malformed part or invalid anchor leaves
// the caller's original buffer and directory untouched.
fn change(book: opc::Book&, paragraph: i64, parent: i64, decision: bool, done: bool, author: const u8[:], text: const u8[:]) -> i64 {
    if !decision && (!valid(author, 64) || !valid(text, 256)) { return -1; }
    var notes: Note[>..] = [];
    if !read_notes(book, notes) { return -1; }
    var tmp = opc::Book { .. };
    opc::clone_book(book, tmp);
    if opc::index(tmp, NOTES) < 0 {
        let empty = str(opc::XML, "<w:comments xmlns:w=\"", markup::WORD_NS, "\"/>");
        if !opc::set_part(tmp, NOTES, empty[..]) { return -1; }
    }
    if opc::index(tmp, EXT) < 0 {
        let empty = str(opc::XML, "<w15:commentsEx xmlns:w15=\"", W15, "\"/>");
        if !opc::set_part(tmp, EXT, empty[..]) { return -1; }
    }
    if !register_part(tmp, false) || !register_part(tmp, true) { return -1; }
    var parent_pid: u8[>..] = [];
    if parent >= 0 {
        for n in notes {
            if n.id != parent || n.parent.len > 0 || n.para < 0 { continue; }
            parent_pid.append(n.pid[..]);
            if parent_pid.len == 0 {
                parent_pid.append(new_pid(tmp)[..]);
                let src = opc::read(tmp, NOTES);
                var parser = xml::parser_new(src[n.para..]);
                let t = xml::next_token(parser);
                let at = n.para + t.name_start + t.name_len;
                let updated = str(src[..at], " xmlns:w14=\"", W14, "\" w14:paraId=\"", parent_pid[..], "\"", src[at..]);
                if !opc::set_part(tmp, NOTES, updated[..]) { return -1; }
            }
            let state = if decision { done } else { n.done };
            if !metadata(tmp, parent_pid[..], "", state) { return -1; }
            break;
        }
        if parent_pid.len == 0 { return -1; }
    }
    var id = parent;
    if !decision {
        id = available(notes[..], parent >= 0);
        if id < 0 || (parent < 0 && !anchor(tmp, paragraph, id)) { return -1; }
        let pid = new_pid(tmp);
        let note = str("<w:comment xmlns:w=\"", markup::WORD_NS, "\" w:id=\"", id, "\" w:author=\"",
            markup::escaped(author, true)[..], "\"><w:p xmlns:w14=\"", W14, "\" w14:paraId=\"", pid[..],
            "\"><w:r><w:t xml:space=\"preserve\">", markup::escaped(text)[..], "</w:t></w:r></w:p></w:comment>");
        if !insert(tmp, NOTES, "comments", note[..]) || !metadata(tmp, pid[..], parent_pid[..], false) { return -1; }
    }
    opc::clone_book(tmp, book);
    return id;
}

fn add(book: opc::Book&, paragraph: i64, author: const u8[:], text: const u8[:]) -> i64 {
    return change(book, paragraph, -1, false, false, author, text);
}

fn reply(book: opc::Book&, id: i64, author: const u8[:], text: const u8[:]) -> bool {
    return id >= 0 && change(book, 0, id, false, false, author, text) >= 0;
}

fn resolve(book: opc::Book&, id: i64, resolved: bool) -> bool {
    return id >= 0 && change(book, 0, id, true, resolved, "", "") >= 0;
}

// A tracked text edit is resolved by id, even when other edits move its byte
// offsets. Never discard a range boundary, field, drawing or nested revision.
fn revision_runs(body: const u8[:], deletion: bool, restored: u8[>..]&) -> bool {
    var p = xml::parser_new(body);
    var depth = 0;
    var properties = false;
    var copied = 0;
    var has_text = false;
    loop {
        let t = xml::next_token(p);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { break; }
        if t.kind == xml::TOK_TEXT || t.kind == xml::TOK_CDATA {
            if depth != 2 && trim(body[t.data_start..t.data_start+t.data_len]).len > 0 { return false; }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_END_ELEM && t.kind != xml::TOK_SELF_CLOSE { return false; }
        let end = t.kind == xml::TOK_END_ELEM;
        if end { depth--; }
        let name = body[t.name_start..t.name_start+t.name_len];
        if !end && find(body[t.data_start..t.data_start+t.data_len],"xmlns") >= 0 { return false; }
        if depth == 0 {
            if name != "w:r" { return false; }
        } else if depth == 1 && name == "w:rPr" {
            properties = t.kind == xml::TOK_START_ELEM;
        } else if depth == 2 && properties {
            if t.kind != xml::TOK_SELF_CLOSE || !starts_with(name,"w:") || name == "w:ins" || name == "w:del" ||
               name == "w:rPrChange" || starts_with(name,"w:comment") { return false; }
        } else if depth == 1 && name == (if deletion { "w:delText" } else { "w:t" }) {
            has_text = true;
            if deletion {
                restored.append(body[copied..t.name_start]);
                restored.append("w:t");
                copied = t.name_start+t.name_len;
            }
        } else if depth != 1 || (name != "w:br" && name != "w:tab" && name != "w:cr") { return false; }
        if t.kind == xml::TOK_START_ELEM { depth++; }
    }
    restored.append(body[copied..]);
    return has_text && depth == 0;
}

// With requested == -1, preview the first change in document order. Desktop
// history stores the selected id, never a moving "first change" command.
fn revision_target(src: const u8[:], requested: i64, span: xml_dom::Span&, deletion: bool&, runs: u8[>..]&) -> i64 {
    if find(src,"<w:ins") < 0 && find(src,"<w:del") < 0 { return -1; }
    var p = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var selected = -1;
    var active = false;
    loop {
        let before = p.pos;
        let t = xml::next_token(p);
        if !xml_dom::step_nest(nest,src,t) { return -1; }
        if t.kind == xml::TOK_EOF { break; }
        let name = src[t.name_start..t.name_start+t.name_len];
        if active && t.kind == xml::TOK_END_ELEM && nest.names.len == 3 {
            span.inner_end = xml_dom::find_tag_open(src,before,t.name_start);
            span.end = p.pos;
            active = false;
            continue;
        }
        if (name != "w:ins" && name != "w:del") || (t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE) { continue; }
        let a = src[t.data_start..t.data_start+t.data_len];
        let id,ok = parse_int(xml_dom::get_attr(a,"w:id")[..]);
        if !ok || id < 0 || id > 2147483647 { return -1; }
        if selected >= 0 {
            if id == selected { return -1; }
            continue;
        }
        if requested >= 0 && requested != id { continue; }
        if t.kind != xml::TOK_START_ELEM || nest.names.len != 4 || find(a,"xmlns") >= 0 { return -1; }
        let path: const u8[:][3] = ["w:document","w:body","w:p"];
        for tag,i in path {
            let parent = nest.names[i];
            if src[parent.name_start..parent.name_start+parent.name_len] != tag ||
               !ooxml::word_element(src,parent,nest.names[..i],"") { return -1; }
        }
        selected = id;
        active = true;
        deletion = name == "w:del";
        span.start = xml_dom::find_tag_open(src,before,t.name_start);
        span.inner_start = p.pos;
    }
    if selected < 0 || active || !revision_runs(src[span.inner_start..span.inner_end],deletion,runs) { return -1; }
    return selected;
}

fn preview_revision(src: const u8[:], doc: writer::WriterDocument&) {
    var span = xml_dom::Span { .. };
    var runs: u8[>..] = [];
    var deletion = false;
    let id = revision_target(src,-1,span,deletion,runs);
    if id < 0 { return; }
    var label: u8[>..] = [];
    if !xml_dom::extract_t_text(runs[..],label) || label.len == 0 { return; }
    doc.pending_revision = id;
    doc.pending_deletion = deletion;
    doc.revision_preview.append(bounded(label[..],96));
}

fn decide_text_revision(book: opc::Book&, id: i64, accept: bool) -> bool {
    let src = opc::read(book,MAIN);
    var span = xml_dom::Span { .. };
    var runs: u8[>..] = [];
    var deletion = false;
    if id < 0 || revision_target(src,id,span,deletion,runs) != id { return false; }
    var out: u8[>..] = [];
    out.append(src[..span.start]);
    if accept != deletion { out.append(runs[..]); }
    out.append(src[span.end..]);
    return xml_dom::validate(out[..]) && opc::set_part(book,MAIN,out[..]);
}
