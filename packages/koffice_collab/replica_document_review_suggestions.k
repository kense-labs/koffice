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

fn suggestion_identity(id: const u8[:], kind: const u8[:], actor: const u8[:], author: const u8[:],
                       date: const u8[:], projection: bool, out: u8[>..]&) {
    out.push('{');
    review_pair(out,"kind",kind);
    review_pair(out,"id",id);
    review_pair(out,"author",author);
    review_pair(out,if projection { "createdAt" } else { "date" },date);
    if actor.len > 0 { review_pair(out,"actorId",actor); }
    if !projection { out.push('}'); }
}

fn suggestion_matches(tree: const DocumentTree&, review: const DocumentReviews&, rec: ReviewEntry,
                      expected: const u8[:], identity: const u8[:]) -> bool {
    if rec.identity < 0 || review.pool[rec.identity..rec.identity+rec.identity_len] != identity { return false; }
    var pos = 0;
    var i = rec.first;
    while i >= 0 {
        let m = review.spans[i].mark;
        if m.len > expected.len-pos || tree.pool[m.off..m.off+m.len] != expected[pos..pos+m.len] { return false; }
        pos += m.len;
        i = review.spans[i].next;
    }
    return pos == expected.len;
}

fn suggest_document(doc: ycrdt::YDoc&, ns: const u8[:], tree: const DocumentTree&, review: DocumentReviews&,
                    mutation: json::Node?, actor: const u8[:]) -> const u8[:] {
    let start = uint_field(mutation,"startUtf16",-1);
    let end = uint_field(mutation,"endUtf16",-1);
    let previous = session_text(mutation,"expectedText");
    let next = session_text(mutation,"replacement");
    let insert = session_text(mutation,"insertionId");
    let remove = session_text(mutation,"deletionId");
    let author = session_text(mutation,"author");
    let date = session_text(mutation,"createdAt");
    let old_len = grapheme::utf16_len(previous);
    let new_len = grapheme::utf16_len(next);
    if old_len > WORD_MAX_TEXT || new_len > WORD_MAX_TEXT { return MUTATION_TOO_LARGE; }
    if start > end || old_len != end-start || insert == remove || !review_timestamp(date) ||
       !record_identifier(author,256) || (old_len > 0) != session_present(mutation,"deletionId") ||
       (new_len > 0) != session_present(mutation,"insertionId") ||
       (old_len > 0 && !record_identifier(remove,246)) || (new_len > 0 && !record_identifier(insert,246)) { return INVALID_MUTATION; }
    let found,err = review_target(doc,tree,mutation,true);
    if err.len > 0 { return err; }
    let p = tree.paragraphs[found];
    if p.end_utf16 > WORD_MAX_TEXT { return WORD_STRUCTURE; }
    var seen = 0;
    var needed = 0;
    for j in 0..2 {
        let id = if j == 0 { remove } else { insert };
        if id.len == 0 { continue; }
        needed++;
        let kind = if j == 0 { "deletion" } else { "insertion" };
        let key = str(kind,":",id);
        let final_index = review_entry(review,"change-decision","",key[..]);
        if review.entries[final_index].claim >= 0 { return WORD_IDENTITY; }
        let index = review_entry(review,"suggestion","",id);
        let rec = review.entries[index];
        if rec.first < 0 { continue; }
        var identity: u8[>..] = [];
        suggestion_identity(id,kind,actor,author,date,true,identity);
        let m = review.spans[rec.first].mark;
        let offset = if j == 0 { start } else { end };
        if rec.last != rec.first || m.text != p.first || m.start != offset ||
           !suggestion_matches(tree,review,rec,if j == 0 { previous } else { next },identity[..]) { return WORD_IDENTITY; }
        seen++;
    }
    if seen > 0 { return if seen == needed { "" } else { WORD_IDENTITY }; }
    for m in tree.marks {
        if p.count != 0 && m.text == p.first && m.start < end && m.end > start &&
           starts_with(ycrdt::map_key(doc,doc.items[m.item]),"documentChange") { return MATCH_CONFLICT; }
    }
    var continuation: u8[>..] = [];
    review_continuation(doc,tree,p,end,"documentChange",continuation);
    let parent = ycrdt::child(doc.items[p.item]);
    let node = if p.count == 0 { ycrdt::append_xml_text(doc,parent) } else { ycrdt::child(doc.items[tree.texts[p.first].item]) };
    // Both runs stay visible until a reviewer decides.
    if new_len > 0 && !ycrdt::text_splice(doc,node,end,0,next,true) { return WORD_STRUCTURE; }
    if old_len > 0 {
        var mark: u8[>..] = [];
        suggestion_identity(remove,"deletion",actor,author,date,false,mark);
        if !ycrdt::insert_text_format(doc,node,start,"documentChange",mark[..]) { return WORD_STRUCTURE; }
    }
    if new_len > 0 {
        var mark: u8[>..] = [];
        suggestion_identity(insert,"insertion",actor,author,date,false,mark);
        if !ycrdt::insert_text_format(doc,node,end,"documentChange",mark[..]) { return WORD_STRUCTURE; }
    }
    if !ycrdt::insert_text_format(doc,node,end+new_len,"documentChange",continuation[..]) { return WORD_STRUCTURE; }
    return "";
}

struct ReviewDecision {
    entry: i64,
    remove: bool,
    id: i64,
    len: i64,
    payload: i64,
    size: i64,
}

fn decision_plan(doc: const ycrdt::YDoc&, tree: const DocumentTree&, review: DocumentReviews&,
                 mutation: json::Node?, actor: const u8[:], changes: ReviewDecision[>..]&, pool: u8[>..]&) -> const u8[:] {
    let author = session_text(mutation,"decidedBy");
    let time = session_text(mutation,"decidedAt");
    let decision = session_text(mutation,"decision");
    if !record_identifier(author,256) || !review_timestamp(time) { return INVALID_MUTATION; }
    let matches = json::member(mutation,"suggestions");
    guard matches else { return INVALID_MUTATION; }
    var count = 0;
    json::each(matches) { target =>
        count++;
        let id = session_text(target,"id");
        let kind = session_text(target,"kind");
        let name = session_text(target,"expectedAuthor");
        let reviewer = session_text(target,"expectedActorId");
        let date = session_text(target,"expectedCreatedAt");
        let text = session_text(target,"expectedText");
        if count > MAX_MATCHES || !record_identifier(id,246) || !record_identifier(name,256) ||
           !review_timestamp(date) || text.len == 0 ||
           (session_present(target,"expectedActorId") && !record_identifier(reviewer,256)) { return INVALID_MUTATION; }
        if grapheme::utf16_len(text) > WORD_MAX_TEXT { return MUTATION_TOO_LARGE; }
        let key = str(kind,":",id);
        let index = review_entry(review,"suggestion","",id);
        let current = review.entries[index];
        if current.used { return INVALID_MUTATION; }
        review.entries[index].used = true;
        let prior = review_entry(review,"change-decision","",key[..]);
        let record = review.entries[prior];
        var payload: u8[>..] = [];
        payload.push('{');
        review_pair(payload,"changeId",id);
        review_pair(payload,"changeKind",kind);
        review_pair(payload,"decidedAt",time);
        review_pair(payload,"decidedBy",author);
        review_pair(payload,"decidedByActorId",actor);
        review_pair(payload,"decision",decision);
        review_pair(payload,"id",key[..]);
        review_pair(payload,"suggestedAt",date);
        review_pair(payload,"suggestedBy",name);
        if reviewer.len > 0 { review_pair(payload,"suggestedByActorId",reviewer); }
        review_pair(payload,"text",text);
        payload.push('}');
        if record.claim >= 0 {
            var claim: u8[>..] = [];
            review_claim_json("change-decision","",key[..],payload[..],claim);
            if record.item < 0 || document_string(doc,record.claim) != claim[..] { return WORD_IDENTITY; }
            if current.first >= 0 { return DOCUMENT_INVALID; }
        } else {
            var identity: u8[>..] = [];
            suggestion_identity(id,kind,reviewer,name,date,true,identity);
            if !suggestion_matches(tree,review,current,text,identity[..]) { return MATCH_CONFLICT; }
            let remove = (decision == "accept") == (kind == "deletion");
            changes.push(ReviewDecision { entry:index,remove:remove,id:pool.len,len:key.len,
                payload:pool.len+key.len,size:payload.len });
            pool.append(key[..]);
            pool.append(payload[..]);
            if pool.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
        }
    }
    if count == 0 { return INVALID_MUTATION; }
    return "";
}

struct ReviewRun {
    parent: ycrdt::Container,
    start: i64,
    end: i64,
    key: i64,
    len: i64,
    remove: bool,
}

fn decide_document(doc: ycrdt::YDoc&, ns: const u8[:], tree: const DocumentTree&, review: DocumentReviews&,
                   mutation: json::Node?, actor: const u8[:]) -> const u8[:] {
    var changes: ReviewDecision[>..] = [];
    var pool: u8[>..] = [];
    let issue = decision_plan(doc,tree,review,mutation,actor,changes,pool);
    if issue.len > 0 || changes.len == 0 { return issue; }
    var selected: i64[>..] = [];
    selected.resize(review.spans.len,0);
    for change in changes {
        var i = review.entries[change.entry].first;
        while i >= 0 {
            selected[i] = if change.remove { 2 } else { 1 };
            i = review.spans[i].next;
        }
    }
    var runs: ReviewRun[>..] = [];
    var rotations: WordRotation[>..] = [];
    var seen: bool[>..] = [];
    seen.resize(doc.items.len,false);
    // Apply later ranges first, so each guarded UTF-16 offset remains valid.
    var i = selected.len;
    while i > 0 {
        i--;
        if selected[i] == 0 { continue; }
        let mark = review.spans[i].mark;
        let text = tree.texts[mark.text];
        let p = tree.paragraphs[text.paragraph];
        if text.embedded { return WORD_STRUCTURE; }
        if p.block_node && !seen[p.item] {
            seen[p.item] = true;
            if !word_rotation(doc,p.item,p.paragraph_id,p.text_id,false,rotations) ||
               !word_ancestors(doc,tree,p.item,seen,rotations) { return DOCUMENT_INVALID; }
        }
        let key = ycrdt::map_key(doc,doc.items[mark.item]);
        runs.push(ReviewRun { parent:ycrdt::child(doc.items[text.item]),start:mark.start,end:mark.end,
            key:pool.len,len:key.len,remove:selected[i] == 2 });
        pool.append(key);
    }
    for run in runs {
        if run.remove {
            if !ycrdt::text_splice(doc,run.parent,run.start,run.end-run.start,"",true) { return WORD_STRUCTURE; }
        } else if !ycrdt::insert_text_format(doc,run.parent,run.start,pool[run.key..run.key+run.len],"null") {
            return WORD_STRUCTURE;
        }
    }
    if !apply_word_rotations(doc,rotations[..]) { return DOCUMENT_INVALID; }
    for change in changes {
        let id = pool[change.id..change.id+change.len];
        let payload = pool[change.payload..change.payload+change.size];
        var claim: u8[>..] = [];
        review_claim_json("change-decision","",id,payload,claim);
        let _,ok = review_map(doc,ycrdt::named(ns,"document.change-decisions"),id,payload);
        if !ok || !ycrdt::array_push(doc,ycrdt::named(ns,"document.record-claims"),claim[..]) ||
           !ycrdt::array_push(doc,ycrdt::named(ns,"document.change-decision-order"),id) { return DOCUMENT_INVALID; }
    }
    return "";
}
