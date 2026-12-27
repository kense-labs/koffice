// Word text commands address a Y.XmlText by a matched run or a guarded
// paragraph identity. Structure edits also rotate Word revision identities.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_document;
import .replica_document_identity;
import .replica_document_structure;

fn document_action(action: const u8[:]) -> bool {
    return action == "document-splice" || action == "document-replace-text" ||
           action == "document-replace-paragraph" || structure_fields(action).len > 0;
}

fn document_parameters(item: json::Node?) -> bool {
    let action = session_text(item,"type");
    let fields = structure_fields(action);
    if fields.len > 0 { return structure_parameters(item,fields); }
    if action == "document-splice" {
        if !session_members(item,"type paragraphId textId indexUtf16 deleteUtf16 expectedSlice insert") ||
           uint_field(item,"indexUtf16",-1) < 0 || uint_field(item,"deleteUtf16",-1) < 0 { return false; }
        for key in split("paragraphId textId expectedSlice insert",' ') {
            let _,ok = json::as_string(json::member(item,key));
            if !ok { return false; }
        }
        return true;
    }
    if action == "document-replace-paragraph" {
        if !session_members(item,"type paragraphId expectedTextId expectedText replacement") { return false; }
        for key in split("paragraphId expectedTextId expectedText replacement",' ') {
            let _,ok = json::as_string(json::member(item,key));
            if !ok { return false; }
        }
        return true;
    }
    if action != "document-replace-text" ||
       !session_members(item,"type search replacement expectedMatches occurrence paragraphId textId indexUtf16") ||
       uint_field(item,"expectedMatches",-1) < 0 { return false; }
    for key in split("search replacement paragraphId textId",' ') {
        if key == "search" || key == "replacement" || session_present(item,key) {
            let _,ok = json::as_string(json::member(item,key));
            if !ok { return false; }
        }
    }
    for key in split("occurrence indexUtf16",' ') {
        if session_present(item,key) && uint_field(item,key,-1) < 0 { return false; }
    }
    return true;
}

fn change_document(doc: ycrdt::YDoc&, ns: const u8[:], item: json::Node?, report: MutationReport&) -> const u8[:] {
    if !document_parameters(item) { return INVALID_MUTATION; }
    var tree = DocumentTree { .. };
    let issue = document_tree(doc,ns,tree);
    if issue.len > 0 { return issue; }
    let action = session_text(item,"type");
    if structure_fields(action).len > 0 { return change_word_structure(doc,ns,tree,item,action); }
    if action == "document-splice" { return document_splice(doc,tree,item,report); }
    if action == "document-replace-paragraph" { return change_paragraph(doc,tree,item); }
    return document_replace(doc,tree,item,report);
}

fn document_splice(doc: ycrdt::YDoc&, tree: const DocumentTree&, item: json::Node?,
                   report: MutationReport&) -> const u8[:] {
    let id = session_text(item,"paragraphId");
    let expected_id = session_text(item,"textId");
    if id.len == 0 || expected_id.len == 0 { return INVALID_MUTATION; }
    let found,issue = word_target(doc,tree,id);
    if issue.len > 0 { return issue; }
    let p = tree.paragraphs[found];
    if p.count == 0 { return WORD_MISSING; }
    if p.count != 1 { return WORD_IDENTITY; }
    let tid = document_id(doc,p.text_id);
    if p.text_id >= 0 && tid.len == 0 { return DOCUMENT_INVALID; }
    if tid[..] != expected_id { return MATCH_CONFLICT; }
    let text = tree.texts[p.first];
    if text.embedded { return WORD_STRUCTURE; }
    let source = tree.pool[text.off..text.off+text.len];
    let index = uint_field(item,"indexUtf16",-1);
    let count = uint_field(item,"deleteUtf16",-1);
    let first = grapheme::utf16_to_byte_offset(source,index);
    let end = grapheme::utf16_to_byte_offset(source,index+count);
    report.index = index;
    report.deleted = count;
    if first < 0 || end < 0 {
        report.length = grapheme::utf16_len(source);
        return RANGE_INVALID;
    }
    if source[first..end] != session_text(item,"expectedSlice") { return MATCH_CONFLICT; }
    let insert = session_text(item,"insert");
    if tree.pool.len-(end-first)+insert.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    let parent = ycrdt::child(doc.items[text.item]);
    if !ycrdt::text_splice(doc,parent,index,count,insert,true) { return WORD_STRUCTURE; }
    return "";
}

fn change_paragraph(doc: ycrdt::YDoc&, tree: const DocumentTree&, item: json::Node?) -> const u8[:] {
    let id = session_text(item,"paragraphId");
    let expected_id = session_text(item,"expectedTextId");
    let pid = canonical_document_id(id);
    let tid = canonical_document_id(expected_id);
    if pid.len == 0 || tid.len == 0 || pid[..] != id || tid[..] != expected_id { return INVALID_MUTATION; }
    let source = session_text(item,"expectedText");
    let replacement = session_text(item,"replacement");
    if grapheme::utf16_len(source) > WORD_MAX_TEXT || grapheme::utf16_len(replacement) > WORD_MAX_TEXT {
        return MUTATION_TOO_LARGE;
    }
    let found,issue = word_target(doc,tree,id);
    if issue.len > 0 { return issue; }
    let p = tree.paragraphs[found];
    if document_string(doc,p.item) != "paragraph" || !word_container(doc,tree,p.item,false) ||
       p.text_id < 0 { return WORD_STRUCTURE; }
    let current = document_id(doc,p.text_id);
    if current.len == 0 { return DOCUMENT_INVALID; }
    if current[..] != expected_id { return MATCH_CONFLICT; }
    if !p.replaceable || p.end_utf16 > WORD_MAX_TEXT { return WORD_STRUCTURE; }
    if tree.pool[p.off..p.off+p.len] != source { return MATCH_CONFLICT; }
    if source == replacement { return ""; }
    var rotations: WordRotation[>..] = [];
    var seen: bool[>..] = [];
    seen.resize(doc.items.len,false);
    if !word_rotation(doc,p.item,p.paragraph_id,p.text_id,false,rotations) ||
       !word_ancestors(doc,tree,p.item,seen,rotations) { return DOCUMENT_INVALID; }
    let parent = ycrdt::child(doc.items[p.item]);
    let node = if p.count == 0 { ycrdt::append_xml_text(doc,parent) }
               else { ycrdt::child(doc.items[tree.texts[p.first].item]) };
    if !ycrdt::text_splice(doc,node,0,p.end_utf16,replacement,true) { return WORD_STRUCTURE; }
    if !apply_word_rotations(doc,rotations[..]) { return DOCUMENT_INVALID; }
    return "";
}

struct DocumentEdit {
    parent: ycrdt::Container,
    paragraph: i64,
    start: i64,
}

fn document_replace(doc: ycrdt::YDoc&, tree: const DocumentTree&, item: json::Node?,
                    report: MutationReport&) -> const u8[:] {
    let search = session_text(item,"search");
    let replacement = session_text(item,"replacement");
    let expected = uint_field(item,"expectedMatches",-1);
    let specific = session_present(item,"occurrence");
    let occurrence = if specific { uint_field(item,"occurrence",-1) } else { 0 };
    let id = session_text(item,"paragraphId");
    let tid = session_text(item,"textId");
    let anchor = if session_present(item,"indexUtf16") { uint_field(item,"indexUtf16",-1) } else { -1 };
    if search.len == 0 || expected < 1 || expected > MAX_MATCHES || (specific && occurrence < 1) ||
       occurrence > expected || (session_present(item,"paragraphId") && id.len == 0) ||
       (session_present(item,"textId") && tid.len == 0) ||
       (!specific && expected != 1 && (anchor >= 0 || id.len > 0 || tid.len > 0)) { return INVALID_MUTATION; }

    var edits: DocumentEdit[>..] = [];
    var hits: MatchPosition[>..] = [];
    var count = 0;
    for t in tree.texts {
        hits.clear();
        let amount = text_positions(tree.pool[t.off..t.off+t.len],search,expected-count,hits);
        for hit,j in hits {
            if specific && occurrence != count+j+1 { continue; }
            if t.embedded { return WORD_STRUCTURE; }
            edits.push(DocumentEdit { parent:ycrdt::child(doc.items[t.item]),paragraph:t.paragraph,start:hit.index_utf16 });
        }
        count += amount;
        if count > MAX_MATCHES { break; }
    }
    if count != expected {
        report.expected = expected;
        report.actual = count;
        return MATCH_CONFLICT;
    }
    if edits.len == 1 {
        let first = edits[0];
        let p = tree.paragraphs[first.paragraph];
        if id.len > 0 && document_string(doc,p.paragraph_id) != id { return MATCH_CONFLICT; }
        if tid.len > 0 && document_string(doc,p.text_id) != tid { return MATCH_CONFLICT; }
        if anchor >= 0 && anchor != first.start {
            report.occurrence = max(1,occurrence);
            report.anchor = anchor;
            report.observed = first.start;
            return MATCH_CONFLICT;
        }
    }
    if search == replacement { return ""; }
    if tree.pool.len+(replacement.len-search.len)*edits.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    var rotations: WordRotation[>..] = [];
    var rows: WordRotation[>..] = [];
    var seen: bool[>..] = [];
    seen.resize(doc.items.len,false);
    var previous = -1;
    for edit in edits {
        if edit.paragraph == previous { continue; }
        previous = edit.paragraph;
        let p = tree.paragraphs[previous];
        if p.block_node && !word_rotation(doc,p.item,p.paragraph_id,p.text_id,false,rotations) { return DOCUMENT_INVALID; }
        if !word_ancestors(doc,tree,p.item,seen,rows) { return DOCUMENT_INVALID; }
    }
    let width = grapheme::utf16_len(search);
    var i = edits.len;
    while i > 0 {
        i--;
        let edit = edits[i];
        if !ycrdt::text_splice(doc,edit.parent,edit.start,width,replacement,true) { return WORD_STRUCTURE; }
    }
    if !apply_word_rotations(doc,rotations[..]) || !apply_word_rotations(doc,rows[..]) { return DOCUMENT_INVALID; }
    return "";
}
