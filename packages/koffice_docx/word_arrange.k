// Arrange direct Word siblings without rebuilding the document or changing
// relationships. Physical order includes tables and paragraphs together,
// while semantic ordinals count just one element type.
namespace word_arrange;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .word_edit;
import .word_remove;
import .semantic;

const PARENT: const u8[:] = "use.office.mutation_parent_unsupported";
const ANCHOR: const u8[:] = "use.office.position_parent_mismatch";
const IDENTITY: const u8[:] = "use.office.word_copy_identity_unsupported";

struct Target {
    owner: xml_dom::Span = xml_dom::Span { .. },
    item: xml_dom::Span = xml_dom::Span { .. },
}

fn edit(book: opc::Book&, op: const u8[:], source: const u8[:], parent: const u8[:],
        placement: ooxml_rich::BlockPosition, other: const u8[:], result: u8[>..]&, second: u8[>..]&,
        changed: bool&, raw_anchor: bool = false) -> const u8[:] {
    changed = false;
    result.clear();
    second.clear();
    if opc::detect_kind(book) != opc::KIND_WORD { return word_edit::TYPE; }
    if placement.index < -1 || (placement.index >= 0 && placement.anchor.len > 0) { return "use.cli.invalid_usage"; }
    if source == "/" || (op == "swap" && other == "/") { return word_edit::INVALID; }
    if op == "remove" {
        var node: u8[>..] = [];
        if !ooxml::get_node_json(book,source,0,node) { return word_edit::MISSING; }
    }
    let doc = opc::read(book,word_edit::DOCUMENT);
    var target = Target { .. };
    var attrs: u8[>..] = [];
    let err = locate(doc,source,target,attrs,true);
    if err.len > 0 { return err; }
    if target.owner.end == 0 { return word_edit::PATH; }
    let container = tag(doc,target.owner);
    let kind = tag(doc,target.item);
    if !allowed(container,kind) { return word_edit::TYPE; }
    var order: xml_dom::Span[>..] = [];
    var end = target.owner.inner_end;
    if !siblings(doc,target.owner,attrs[..],order,end) { return word_edit::XML_ERROR; }
    let prefix = source[..rfind(source,"/")];
    var updated: u8[>..] = [];
    if op == "remove" {
        let issue = remove(book,source,target,order[..]);
        if issue.len > 0 { return issue; }
        result.append(source);
        changed = true;
        return "";
    } else if op == "swap" {
        var right = Target { .. };
        var right_attrs: u8[>..] = [];
        let issue = locate(doc,other,right,right_attrs,true);
        if issue.len > 0 { return issue; }
        if right.owner.end == 0 { return word_edit::PATH; }
        if !allowed(tag(doc,right.owner),tag(doc,right.item)) { return word_edit::TYPE; }
        if target.owner.start != right.owner.start { return PARENT; }
        if target.item.start == right.item.start {
            var current: u8[>..] = [];
            if !ooxml::get_node_json(book,source,0,current) || !ooxml::get_node_json(book,other,0,current) { return word_edit::MISSING; }
            result.append(source);
            second.append(other);
            return "";
        }
        if !xml_dom::swap_spans(doc,target.item,right.item,updated) { return word_edit::XML_ERROR; }
        let same_kind = kind == tag(doc,right.item);
        write_path(doc,order[..],prefix,target.item,right.item.start,same_kind,result);
        write_path(doc,order[..],other[..rfind(other,"/")],right.item,target.item.start,same_kind,second);
    } else if op == "move" || op == "copy" {
        let copy = op == "copy";
        if parent.len > 0 {
            var to = Target { .. };
            var to_attrs: u8[>..] = [];
            let issue = locate(doc,if parent == "/" { "/body" } else { parent },to,to_attrs);
            if issue.len > 0 { return issue; }
            if to.item.start != target.owner.start { return PARENT; }
        }
        let item = doc[target.item.start..target.item.end];
        if copy && kind == "tc" { return "use.office.word_copy_unsupported"; }
        if copy && !identity_free(item) { return IDENTITY; }
        let at,issue = position(doc,target,order[..],end,placement,copy,raw_anchor);
        if issue.len > 0 { return issue; }
        write_path(doc,order[..],prefix,target.item,at,copy,result);
        if copy { format(updated,doc[..at],item,doc[at..]); }
        else if at <= target.item.start {
            format(updated,doc[..at],item,doc[at..target.item.start],doc[target.item.end..]);
        } else if at >= target.item.end {
            format(updated,doc[..target.item.start],doc[target.item.end..at],item,doc[at..]);
        } else { return word_edit::XML_ERROR; }
    } else { return word_edit::TYPE; }
    if !xml_dom::validate(updated[..]) || !opc::set_part(book,word_edit::DOCUMENT,updated[..]) {
        result.clear();
        second.clear();
        return "use.office.arrange_failed";
    }
    changed = true;
    return "";
}

fn tag(doc: const u8[:], item: xml_dom::Span) -> const u8[:] {
    return ooxml::view_tag(doc[item.start..item.end]);
}

fn allowed(owner: const u8[:], kind: const u8[:]) -> bool {
    if owner == "body" || owner == "tc" { return kind == "p" || kind == "tbl"; }
    return (owner == "p" && kind == "r") || (owner == "tbl" && kind == "tr") || (owner == "tr" && kind == "tc");
}

fn locate(doc: const u8[:], path: const u8[:], target: Target&, attrs: u8[>..]&,
          result_parent: bool = false) -> const u8[:] {
    if path == "/" { return word_edit::PATH; }
    if path.len < 2 || path[0] != '/' || ends_with(path,"/") || find(path,"//") >= 0 { return word_edit::INVALID; }
    if path != "/body" && !starts_with(path,"/body/") { return word_edit::PATH; }
    if !ooxml::word_location_with_attrs(doc,"/body","",target.item,attrs) { return word_edit::XML_ERROR; }
    if path == "/body" { return ""; }
    var items: xml_dom::Span[>..] = [];
    let last = rfind(path,"/");
    var offset = 5;
    for segment in split(path[6..],'/') {
        let final = offset == last;
        offset += segment.len+1;
        let name = ooxml::named_base(segment);
        let kind = if name == "paragraph" { "p" } else if name == "run" { "r" } else if name == "table" { "tbl" }
                   else if name == "cell" { "tc" } else { name };
        if kind != "p" && kind != "tbl" && kind != "tc" && kind != "tr" && kind != "r" && kind != "hyperlink" {
            return word_edit::PATH;
        }
        let number = if segment == name { 1 } else { ooxml::parse_one_based_index(segment,str(name,"[")[..]) };
        if number < 1 { return word_edit::INVALID; }
        // The destination keeps the supplied parent path. A noncanonical
        // parent cannot be addressed by get after the operation.
        if result_parent && !final && segment != str(kind,"[",number,"]")[..] { return word_edit::MISSING; }
        target.owner = target.item;
        let start = target.owner.start;
        let src = doc[start..target.owner.end];
        if !ooxml::word_children(src,attrs[..],kind,items) { return word_edit::XML_ERROR; }
        var n = 0;
        for item in items {
            let child = src[item.start..item.end];
            if kind == "r" && ooxml::comment_reference_only(child) { continue; }
            n++;
            if n != number { continue; }
            target.item = item;
            target.item.start += start;
            target.item.end += start;
            target.item.inner_start += start;
            target.item.inner_end += start;
            if !final {
                let _ = ooxml::inherit_word_attrs(attrs,child);
            }
            break;
        }
        if n != number { return word_edit::MISSING; }
    }
    return "";
}

fn siblings(doc: const u8[:], parent: xml_dom::Span, attrs: const u8[:], out: xml_dom::Span[>..]&, end: i64&) -> bool {
    let src = doc[parent.start..parent.end];
    let owner = ooxml::view_tag(src);
    var children: xml_dom::Span[>..] = [];
    if !ooxml::view_children(src,children) { return false; }
    for item in children {
        let value = src[item.start..item.end];
        let kind = ooxml::view_tag(value);
        if !ooxml::word_fragment(value,attrs) { continue; }
        if owner == "body" && kind == "sectPr" { end = parent.start+item.start; continue; }
        if !allowed(owner,kind) || (kind == "r" && ooxml::comment_reference_only(value)) { continue; }
        if parent.start+item.end > end { return false; }
        var child = item;
        child.start += parent.start;
        child.end += parent.start;
        out.push(child);
    }
    return true;
}

fn write_path(doc: const u8[:], order: const xml_dom::Span[:], prefix: const u8[:], source: xml_dom::Span,
              at: i64, retain_slot: bool, out: u8[>..]&) {
    let kind = tag(doc,source);
    var n = 1;
    for item in order {
        if item.start >= at { break; }
        if (retain_slot || item.start != source.start) && tag(doc,item) == kind { n++; }
    }
    format(out,prefix,"/",kind,"[",n,"]");
}

fn position(doc: const u8[:], target: Target, order: const xml_dom::Span[:], end: i64,
            placement: ooxml_rich::BlockPosition, copy: bool, raw_anchor: bool) -> i64, const u8[:] {
    if placement.anchor.len > 0 {
        if placement.anchor == "/" { return 0,word_edit::INVALID; }
        var anchor = Target { .. };
        var attrs: u8[>..] = [];
        let issue = locate(doc,placement.anchor,anchor,attrs);
        if issue.len > 0 { return 0,issue; }
        if !allowed(tag(doc,target.owner),tag(doc,anchor.item)) { return 0,word_edit::TYPE; }
        if anchor.owner.start != target.owner.start { return 0,ANCHOR; }
        if raw_anchor { return if placement.after { anchor.item.end } else { anchor.item.start },""; }
        if !placement.after && (copy || anchor.item.start != target.item.start) { return anchor.item.start,""; }
        return next_slot(order,anchor.item.start,target.item.start,end,copy),"";
    }
    if placement.index < 0 {
        if !copy { return end,""; }
        return if raw_anchor { target.item.end } else { next_slot(order,target.item.start,target.item.start,end,true) },"";
    }
    let kind = tag(doc,target.item);
    var n = 0;
    for item in order {
        if (!copy && item.start == target.item.start) || tag(doc,item) != kind { continue; }
        if n == placement.index { return item.start,""; }
        n++;
    }
    if placement.index > n { return 0,"use.office.position_invalid"; }
    return end,"";
}

// Anchor insertion is before the next movable sibling. Intervening XML
// (including field markers and whitespace) retains its original position.
fn next_slot(order: const xml_dom::Span[:], after: i64, source: i64, end: i64, copy: bool) -> i64 {
    for item in order {
        if item.start > after && (copy || item.start != source) { return item.start; }
    }
    return end;
}

fn identity_free(src: const u8[:]) -> bool {
    var parser = xml::parser_new(src);
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    loop {
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_ERR { return false; }
        if token.kind == xml::TOK_EOF { return true; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        if name == "bookmarkStart" || name == "bookmarkEnd" || name == "commentRangeStart" ||
           name == "commentRangeEnd" || name == "commentReference" || name == "footnoteReference" ||
           name == "endnoteReference" || name == "drawing" || name == "object" || name == "pict" { return false; }
        let attrs = src[token.data_start..token.data_start+token.data_len];
        var pos = 0;
        while xml::next_attr(attrs,pos,key,value) {
            let k = xml_dom::local_name(key[..]);
            if k == "id" || k == "paraId" || k == "textId" || k == "anchor" || k == "editId" || k == "durableId" { return false; }
        }
    }
}
