// Native review payloads use guarded paragraph anchors and immutable IDs.
// The existing flat proposal API remains separate from the Yjs document.
namespace collab;
import std;
import json;
import .crdt;
import koffice_grapheme;
import .yjs_v1;
import .containers;
import .replica_document_review_comments;
import .replica_document_review_suggestions;
import .replica;
import .replica_value;
import .session_model;
import .markdown_mutation;
import .replica_document;
import .replica_document_reviews;
import .replica_document_identity;

fn document_review(action: const u8[:]) -> bool {
    return action == "document-comment-create" || action == "document-comment-reply" ||
           action == "document-comment-set-resolved" || action == "document-comment-delete" ||
           action == "document-suggestion-create" || action == "document-suggestion-decide";
}

fn legacy_document_review(item: json::Node?) -> bool {
    let action = session_text(item,"type");
    if action == "document-suggestion-decide" {
        return session_members(item,"type id decision") && session_present(item,"id");
    }
    return (action == "document-comment-create" || action == "document-suggestion-create") &&
           session_members(item,"type text id") && session_present(item,"text");
}

fn review_strings(item: json::Node?, names: const u8[:], optional: bool = false) -> bool {
    for key in split(names,' ') {
        if optional && !session_present(item,key) { continue; }
        let _,ok = json::as_string(json::member(item,key));
        if !ok { return false; }
    }
    return true;
}

fn document_review_parameters(item: json::Node?) -> bool {
    let action = session_text(item,"type");
    if action == "document-comment-create" || action == "document-suggestion-create" {
        if !review_strings(item,"paragraphId expectedTextId expectedText author createdAt") ||
           uint_field(item,"startUtf16",-1) < 0 || uint_field(item,"endUtf16",-1) < 0 { return false; }
        if action == "document-comment-create" {
            return session_members(item,"type commentId paragraphId expectedTextId startUtf16 endUtf16 expectedText author createdAt text") &&
                   review_strings(item,"commentId text");
        }
        return session_members(item,"type paragraphId expectedTextId startUtf16 endUtf16 expectedText replacement insertionId deletionId author createdAt") &&
               review_strings(item,"replacement") && review_strings(item,"insertionId deletionId",true);
    }
    if action == "document-comment-reply" {
        return session_members(item,"type commentId replyId author createdAt text") &&
               review_strings(item,"commentId replyId author createdAt text");
    }
    if action == "document-comment-set-resolved" {
        let _,ok = json::as_bool(json::member(item,"resolved"));
        return ok && session_members(item,"type commentId resolved") && review_strings(item,"commentId");
    }
    if action == "document-comment-delete" {
        return session_members(item,"type commentId replyId") && review_strings(item,"commentId") &&
               review_strings(item,"replyId",true);
    }
    if action != "document-suggestion-decide" || !session_members(item,"type suggestions decision decidedBy decidedAt") ||
       !review_strings(item,"decidedBy decidedAt") { return false; }
    let decision = session_text(item,"decision");
    if decision != "accept" && decision != "reject" { return false; }
    let matches = json::member(item,"suggestions");
    guard matches else { return false; }
    match matches.val { Arr => {}, _ => { return false; }, }
    json::each(matches) { entry =>
        let kind = session_text(entry,"kind");
        if (kind != "insertion" && kind != "deletion") ||
           !session_members(entry,"kind id expectedAuthor expectedActorId expectedCreatedAt expectedText") ||
           !review_strings(entry,"id expectedAuthor expectedCreatedAt expectedText") ||
           !review_strings(entry,"expectedActorId",true) { return false; }
    }
    return true;
}

fn document_review_allowed(action: const u8[:], mode: i64) -> bool {
    return if action == "document-suggestion-create" { mode == MODE_SUGGEST }
                    else if action == "document-suggestion-decide" { mode == MODE_EDIT }
                    else { mode == MODE_COMMENT || mode == MODE_EDIT };
}

fn change_document_review(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?,
                          actor: const u8[:], mode: i64) -> const u8[:] {
    if !document_review_parameters(mutation) { return INVALID_MUTATION; }
    let action = session_text(mutation,"type");
    if !document_review_allowed(action,mode) { return "office.collaboration.mutation_forbidden"; }
    var tree = DocumentTree { .. };
    let issue = document_tree(doc,ns,tree);
    if issue.len > 0 { return issue; }
    var review = DocumentReviews { .. };
    var checked: u8[>..] = [];
    let prior = collect_document_reviews(doc,ns,tree,review,checked);
    if prior.len != 0 { return prior; }
    let edited = if action == "document-suggestion-create" { suggest_document(doc,ns,tree,review,mutation,actor) }
                 else if action == "document-suggestion-decide" { decide_document(doc,ns,tree,review,mutation,actor) }
                 else { comment_document(doc,ns,tree,review,mutation,actor,mode) };
    if edited.len > 0 { return edited; }
    // Only publish a replica that can still reconstruct its review records.
    checked.clear();
    let refreshed = document_tree(doc,ns,tree);
    if refreshed.len > 0 { return refreshed; }
    return document_reviews(doc,ns,tree,checked);
}

fn review_target(doc: const ycrdt::YDoc&, tree: const DocumentTree&, mutation: json::Node?,
                 suggestion: bool) -> i64,const u8[:] {
    let id = session_text(mutation,"paragraphId");
    let expected = session_text(mutation,"expectedTextId");
    let pid = canonical_document_id(id);
    let tid = canonical_document_id(expected);
    if pid.len == 0 || pid[..] != id || tid.len == 0 || tid[..] != expected { return -1,INVALID_MUTATION; }
    let index = document_paragraph(doc,tree,id);
    if index == -2 { return -1,DOCUMENT_INVALID; }
    if index < 0 || !tree.paragraphs[index].block_node { return -1,MATCH_CONFLICT; }
    let p = tree.paragraphs[index];
    let current = document_id(doc,p.text_id);
    if suggestion && document_string(doc,p.item) != "paragraph" { return -1,WORD_STRUCTURE; }
    if current[..] != expected { return -1,MATCH_CONFLICT; }
    if p.objects || p.count > 1 || (!suggestion && p.count == 0) { return -1,WORD_STRUCTURE; }
    let source = tree.pool[p.off..p.off+p.len];
    let start = uint_field(mutation,"startUtf16",-1);
    let end = uint_field(mutation,"endUtf16",-1);
    let a = grapheme::utf16_to_byte_offset(source,start);
    let b = grapheme::utf16_to_byte_offset(source,end);
    if a < 0 || b < 0 { return -1,RANGE_INVALID; }
    if source[a..b] != session_text(mutation,"expectedText") { return -1,MATCH_CONFLICT; }
    return index,"";
}

fn review_bool(doc: ycrdt::YDoc&, parent: ycrdt::Container, key: const u8[:], value: bool) -> bool {
    let it = ycrdt::YItem { client:doc.client_id,clock:ycrdt::ydoc_clock(doc,doc.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_ANY,any_kind:if value { 120 } else { 121 },.. };
    return ycrdt::write_map_item(doc,it,key);
}

fn review_pair(out: u8[>..]&, key: const u8[:], value: const u8[:]) {
    if out.len > 0 && out[out.len-1] != '{' { out.push(','); }
    json::format_string(out,key);
    out.push(':');
    json::format_string(out,value);
}

fn review_map(doc: ycrdt::YDoc&, parent: ycrdt::Container, id: const u8[:], payload: const u8[:]) -> ycrdt::Container,bool {
    let rec,ok = ycrdt::map_type(doc,parent,id,1);
    if !ok { return rec,false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let obj,err = json::parse(payload,nodes,decoded);
    guard obj else { return rec,false; }
    if err.len > 0 { return rec,false; }
    json::each(obj) { member =>
        if !ycrdt::map_json(doc,rec,member.key,member) { return rec,false; }
    }
    return rec,true;
}

// A closing format is inserted after the existing zero-width markers.
// Restore the style of the next character, including an adjacent review.
fn review_continuation(doc: const ycrdt::YDoc&, tree: const DocumentTree&, paragraph: DocumentParagraph,
                       end: i64, key: const u8[:], out: u8[>..]&) {
    if paragraph.count > 0 {
        for m in tree.marks {
            if m.text == paragraph.first && m.start == end && ycrdt::map_key(doc,doc.items[m.item]) == key {
                out.append(document_string(doc,m.item));
                return;
            }
        }
    }
    out.append("null");
}
