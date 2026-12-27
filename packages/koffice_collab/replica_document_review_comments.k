namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .xml_items;
import .replica;
import .replica_value;
import .session_model;
import .markdown_mutation;
import .replica_document;
import .replica_document_identity;
import .replica_document_reviews;
import .replica_document_review_change;

fn comment_field(value: const u8[:]) -> bool {
    return trim(value).len > 0 && grapheme::utf16_len(value) <= WORD_MAX_TEXT;
}

fn comment_document(doc: ycrdt::YDoc&, ns: const u8[:], tree: const DocumentTree&, review: DocumentReviews&,
                    mutation: json::Node?, actor: const u8[:], mode: i64) -> const u8[:] {
    let action = session_text(mutation,"type");
    let id = session_text(mutation,"commentId");
    let reply = session_text(mutation,"replyId");
    let replying = session_present(mutation,"replyId");
    if !record_identifier(id,256) || (replying && !record_identifier(reply,256)) { return INVALID_MUTATION; }
    let index = review_entry(review,"comment","",id);
    let entry = review.entries[index];
    if action != "document-comment-create" && entry.item < 0 { return MATCH_CONFLICT; }
    if action == "document-comment-set-resolved" {
        let rec = ycrdt::child(doc.items[entry.item]);
        let current = ycrdt::map_index(doc,rec,"resolved");
        let resolved,_ = json::as_bool(json::member(mutation,"resolved"));
        if current < 0 { return DOCUMENT_INVALID; }
        if resolved == (doc.items[current].any_kind == 120) { return ""; }
        if !review_bool(doc,rec,"resolved",resolved) { return DOCUMENT_INVALID; }
        return "";
    }
    var records = ycrdt::named(ns,"document.comments");
    var order = ycrdt::named(ns,"document.comment-order");
    var selected = entry;
    if replying {
        let rec = ycrdt::child(doc.items[entry.item]);
        let children = ycrdt::map_index(doc,rec,"replies");
        let positions = ycrdt::map_index(doc,rec,"replyOrder");
        if children < 0 || positions < 0 { return DOCUMENT_INVALID; }
        records = ycrdt::child(doc.items[children]);
        order = ycrdt::child(doc.items[positions]);
        let reply_idx = review_entry(review,"comment-reply",id,reply);
        selected = review.entries[reply_idx];
    }
    let key = if replying { reply } else { id };
    if action == "document-comment-delete" {
        if selected.item < 0 { return MATCH_CONFLICT; }
        let rec = ycrdt::child(doc.items[selected.item]);
        if mode != MODE_EDIT && document_string(doc,ycrdt::map_index(doc,rec,"actorId")) != actor {
            return "office.collaboration.permission_denied";
        }
        if !replying && !clear_comment_marks(doc,tree,id) { return WORD_STRUCTURE; }
        if !ycrdt::delete_shared_type(doc,rec) || !ycrdt::array_remove_string(doc,order,key) { return DOCUMENT_INVALID; }
        return "";
    }
    let author = session_text(mutation,"author");
    let date = session_text(mutation,"createdAt");
    let text = session_text(mutation,"text");
    if !comment_field(author) || !comment_field(text) || !review_timestamp(date) { return INVALID_MUTATION; }
    var payload: u8[>..] = [];
    payload.push('{');
    review_pair(payload,"actorId",actor);
    review_pair(payload,"author",author);
    review_pair(payload,"date",date);
    review_pair(payload,"id",key);
    if !replying { payload.append(",\"resolved\":false"); }
    review_pair(payload,"text",text);
    payload.push('}');
    var claim: u8[>..] = [];
    review_claim_json(if replying { "comment-reply" } else { "comment" },if replying { id } else { "" },key,payload[..],claim);
    if selected.claim >= 0 && document_string(doc,selected.claim) != claim[..] { return WORD_IDENTITY; }
    let start = uint_field(mutation,"startUtf16",-1);
    let end = uint_field(mutation,"endUtf16",-1);
    var continuation: u8[>..] = [];
    var node = ycrdt::Container { .. };
    if !replying {
        if start >= end || !comment_field(session_text(mutation,"expectedText")) { return INVALID_MUTATION; }
        let p,err = review_target(doc,tree,mutation,false);
        if err.len > 0 { return err; }
        let t = tree.paragraphs[p].first;
        review_continuation(doc,tree,tree.paragraphs[p],end,"documentComment",continuation);
        node = ycrdt::child(doc.items[tree.texts[t].item]);
        if selected.item >= 0 {
            if selected.first < 0 || selected.first != selected.last { return MATCH_CONFLICT; }
            let mark = review.spans[selected.first].mark;
            if mark.text != t || mark.start != start || mark.end != end { return MATCH_CONFLICT; }
            return "";
        }
        for m in tree.marks {
            if m.text == t && m.start < end && m.end > start &&
               starts_with(ycrdt::map_key(doc,doc.items[m.item]),"documentComment") { return MATCH_CONFLICT; }
        }
    } else if selected.item >= 0 { return ""; }

    let rec,ok = review_map(doc,records,key,payload[..]);
    if !ok || !ycrdt::array_push(doc,order,key) { return DOCUMENT_INVALID; }
    if selected.claim < 0 && !ycrdt::array_push(doc,ycrdt::named(ns,"document.record-claims"),claim[..]) { return DOCUMENT_INVALID; }
    if replying { return ""; }
    let _,has_map = ycrdt::map_type(doc,rec,"replies",1);
    let _,has_order = ycrdt::map_type(doc,rec,"replyOrder",0);
    if !has_map || !has_order || !review_bool(doc,ycrdt::named(ns,"document.options"),"commentsPresent",true) { return DOCUMENT_INVALID; }
    var mark: u8[>..] = [];
    mark.push('{');
    review_pair(mark,"id",id);
    mark.push('}');
    if !ycrdt::insert_text_format(doc,node,start,"documentComment",mark[..]) ||
       !ycrdt::insert_text_format(doc,node,end,"documentComment",continuation[..]) { return WORD_STRUCTURE; }
    return "";
}

// Build stable client/clock anchors before additions can split existing runs.
struct ReviewClear {
    parent: ycrdt::Container,
    start: i64,
    key_off: i64,
    key_len: i64,
}

fn clear_comment_marks(doc: ycrdt::YDoc&, tree: const DocumentTree&, id: const u8[:]) -> bool {
    var plan: ReviewClear[>..] = [];
    var pool: u8[>..] = [];
    var previous = -1;
    for m in tree.marks {
        if previous == m.item { continue; }
        let key = ycrdt::map_key(doc,doc.items[m.item]);
        if !starts_with(key,"documentComment") { continue; }
        previous = m.item;
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let mark,err = json::parse(document_string(doc,m.item),nodes,decoded);
        if err.len > 0 { return false; }
        if session_text(mark,"id") != id { continue; }
        let text = tree.texts[m.text];
        plan.push(ReviewClear { parent:ycrdt::child(doc.items[text.item]),start:m.start,key_off:pool.len,key_len:key.len });
        pool.append(key);
    }
    for op in plan {
        if !ycrdt::insert_text_format(doc,op.parent,op.start,pool[op.key_off..op.key_off+op.key_len],"null") { return false; }
    }
    return true;
}
