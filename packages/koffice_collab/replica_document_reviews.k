// A decision is an immutable, ordered record. Reconstruct its canonical JSON
// from live children before checking the browser's independent claim.
namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .yjs_v1;
import .replica_document;
import .session_model;
import .replica;
import .replica_value;
import koffice_grapheme;


fn document_fingerprint(doc: const ycrdt::YDoc&, tree: const DocumentTree&, rec: i64, out: u8[>..]&) -> bool {
    let fields = "changeId changeKind decidedAt decidedBy decidedByActorId decision id suggestedAt suggestedBy suggestedByActorId text";
    let id = ycrdt::map_key(doc,doc.items[rec]);
    var values: i64[..11] = [];
    for _ in 0..11 { values.push(-1); }
    var i = tree.branches[rec].first;
    while i >= 0 {
        let it = doc.items[i];
        if !it.has_sub || it.tag != yjs::TAG_ANY || it.any_kind != 119 { return false; }
        let key = ycrdt::map_key(doc,it);
        var pos = -1;
        for name,j in split(fields,' ') {
            if name == key { pos = j; break; }
        }
        if pos < 0 || values[pos] >= 0 { return false; }
        values[pos] = i;
        i = tree.branches[i].next;
    }
    let kind = document_string(doc,values[1]);
    if kind != "insertion" && kind != "deletion" && kind != "formatting" &&
       kind != "paragraph-formatting" && kind != "numbering" && kind != "move" { return false; }
    let expected = str(kind,":",document_string(doc,values[0]));
    let action = document_string(doc,values[5]);
    if expected[..] != id || document_string(doc,values[6]) != id || (action != "accept" && action != "reject") { return false; }
    out.push('{');
    for key,j in split(fields,' ') {
        if values[j] < 0 && (j == 4 || j == 9) { continue; }
        let value = document_string(doc,values[j]);
        if values[j] < 0 { return false; }
        if key == "text" {
            // Whitespace is valid tracked text, e.g. a deleted space.
            if value.len == 0 || grapheme::utf16_len(value) > 1048576 { return false; }
        } else if key == "suggestedAt" || key == "decidedAt" {
            if !review_timestamp(value) { return false; }
        } else if !record_identifier(value,256) { return false; }
        if j > 0 { out.push(','); }
        json::format_string(out,key);
        out.push(':');
        json::format_string(out,value);
    }
    out.push('}');
    return true;
}


// Records are ordered by their Y.Array, suggestions by first visible span.
// Claims can outlive a deleted record and must never resurrect its contents.
struct ReviewEntry {
    key: i64,
    len: i64,
    chain: i64,
    item: i64 = -1,
    claim: i64 = -1,
    first: i64 = -1,
    last: i64 = -1,
    identity: i64 = -1,
    identity_len: i64 = 0,
    used: bool = false,
}

struct ReviewSpan {
    mark: DocumentMark,
    next: i64 = -1,
}

root struct DocumentReviews {
    slots: i64[>..] = [],
    entries: ReviewEntry[>..] = [],
    pool: u8[>..] = [],
    spans: ReviewSpan[>..] = [],
    suggestions: i64[>..] = [],
    comments: i64[>..] = [],
    decisions: i64[>..] = [],
    records: i64 = 0,
    used: i64 = 0,
}

fn review_entry(review: DocumentReviews&, kind: const u8[:], parent: const u8[:], id: const u8[:]) -> i64 {
    let key = str(kind,":",parent.len,":",parent,id);
    let slot = (hash(key[..]) % (review.slots.len as u64)) as i64;
    var i = review.slots[slot];
    while i >= 0 {
        let entry = review.entries[i];
        if key[..] == review.pool[entry.key..entry.key+entry.len] { return i; }
        i = entry.chain;
    }
    let index = review.entries.len;
    review.entries.push(ReviewEntry { key:review.pool.len,len:key.len,chain:review.slots[slot],.. });
    review.pool.append(key[..]);
    review.slots[slot] = index;
    return index;
}

fn review_claim(doc: const ycrdt::YDoc&, review: DocumentReviews&, i: i64) -> bool {
    let raw = document_string(doc,i);
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let claim,err = json::parse(raw,nodes,decoded);
    if err.len > 0 || !session_members(claim,"fingerprint kind id parentId") { return false; }
    let kind = session_text(claim,"kind");
    let id = session_text(claim,"id");
    let parent = session_text(claim,"parentId");
    let fingerprint = session_text(claim,"fingerprint");
    if kind != "comment" && kind != "comment-reply" && kind != "change-decision" && kind != "bibliography-source" { return false; }
    if !record_identifier(id,256) || (kind == "comment-reply") != (parent.len > 0) ||
       (parent.len > 0 && !record_identifier(parent,256)) || fingerprint.len == 0 { return false; }
    var canonical: u8[>..] = [];
    review_claim_json(kind,parent,id,fingerprint,canonical);
    if raw != canonical[..] { return false; }
    let index = review_entry(review,kind,parent,id);
    let prior = review.entries[index].claim;
    if prior >= 0 && document_string(doc,prior) != raw { return false; }
    review.entries[index].claim = i;
    return true;
}

fn review_record(doc: const ycrdt::YDoc&, review: DocumentReviews&, i: i64, kind: const u8[:], parent: const u8[:]) -> bool {
    let it = doc.items[i];
    if !it.has_sub || it.tag != yjs::TAG_TYPE || it.type_kind != 1 { return false; }
    let id = ycrdt::map_key(doc,it);
    if id.len == 0 { return false; }
    let index = review_entry(review,kind,parent,id);
    if review.entries[index].item >= 0 { return false; }
    review.entries[index].item = i;
    review.records++;
    return true;
}

fn review_order(doc: const ycrdt::YDoc&, review: DocumentReviews&, i: i64, kind: const u8[:], parent: const u8[:]) -> i64 {
    let it = doc.items[i];
    if it.has_sub || it.tag != yjs::TAG_ANY || it.any_kind != 119 { return -1; }
    let index = review_entry(review,kind,parent,document_string(doc,i));
    let rec = review.entries[index];
    if rec.claim < 0 || rec.item < 0 { return -1; }
    if rec.used { return -2; }
    review.entries[index].used = true;
    review.used++;
    return index;
}

fn review_mark(doc: const ycrdt::YDoc&, tree: const DocumentTree&, review: DocumentReviews&, m: DocumentMark) -> bool {
    let key = ycrdt::map_key(doc,doc.items[m.item]);
    let comment = starts_with(key,"documentComment");
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let obj,err = json::parse(document_string(doc,m.item),nodes,decoded);
    let id = session_text(obj,"id");
    if err.len != 0 || id.len == 0 { return false; }
    let index = review_entry(review,if comment { "comment" } else { "suggestion" },"",id);
    let old = review.entries[index];
    var part = m;
    if comment {
        if !session_members(obj,"id") { return false; }
        part.end += m.paragraph_start-m.start;
        part.start = m.paragraph_start;
    } else {
        let kind = session_text(obj,"kind");
        if kind == "formatting" { return true; }
        if !session_members(obj,"kind id author date actorId") || (kind != "insertion" && kind != "deletion") || m.len == 0 { return false; }
        var identity: u8[>..] = [];
        identity.push('{');
        for name in split("kind id author date actorId",' ') {
            if name == "actorId" && !session_present(obj,name) { continue; }
            let value = session_text(obj,name);
            if value.len == 0 { return false; }
            if name != "kind" { identity.push(','); }
            json::format_string(identity,if name == "date" { "createdAt" } else { name });
            identity.push(':');
            json::format_string(identity,value);
        }
        if old.identity < 0 {
            review.entries[index].identity = review.pool.len;
            review.entries[index].identity_len = identity.len;
            review.pool.append(identity[..]);
            review.suggestions.push(index);
        } else if identity[..] != review.pool[old.identity..old.identity+old.identity_len] { return false; }
    }
    if old.last >= 0 {
        let prior = review.spans[old.last].mark;
        let same = prior.text == part.text || (comment && tree.texts[prior.text].paragraph == tree.texts[part.text].paragraph);
        if same && prior.start == part.start && prior.end == part.end { return true; }
        if same && prior.end == part.start && prior.off+prior.len == part.off {
            review.spans[old.last].mark.end = part.end;
            review.spans[old.last].mark.len += part.len;
            return true;
        }
        review.spans[old.last].next = review.spans.len;
    } else { review.entries[index].first = review.spans.len; }
    review.entries[index].last = review.spans.len;
    review.spans.push(ReviewSpan { mark:part,.. });
    return true;
}

fn review_spans(doc: const ycrdt::YDoc&, tree: const DocumentTree&, review: const DocumentReviews&, entry: ReviewEntry, out: u8[>..]&) -> bool {
    var index = entry.first;
    while index >= 0 {
        let mark = review.spans[index].mark;
        let p = tree.paragraphs[tree.texts[mark.text].paragraph];
        if index != entry.first { out.push(','); }
        format(out,"{\"startUtf16\":",mark.start,",\"endUtf16\":",mark.end);
        if !document_ids(doc,p,true,out) { return false; }
        out.append(",\"text\":");
        json::format_string(out,tree.pool[mark.off..mark.off+mark.len]);
        out.push('}');
        index = review.spans[index].next;
        if out.len > MAX_MESSAGE { return false; }
    }
    out.push(']');
    return true;
}

fn review_message(doc: const ycrdt::YDoc&, tree: const DocumentTree&, item: i64, reply: bool, out: u8[>..]&) -> i64,i64,bool {
    let id = ycrdt::map_key(doc,doc.items[item]);
    var replies = -1;
    var order = -1;
    var seen = 0;
    var fields = 0;
    out.push('{');
    var pos = tree.branches[item].first;
    while pos >= 0 {
        let i = pos;
        pos = tree.branches[i].next;
        let it = doc.items[i];
        if !it.has_sub { return -1,-1,false; }
        let key = ycrdt::map_key(doc,it);
        if key == "replies" || key == "replyOrder" {
            if reply || it.tag != yjs::TAG_TYPE { return -1,-1,false; }
            if key == "replies" && it.type_kind == 1 { replies = i; }
            else if key == "replyOrder" && it.type_kind == 0 { order = i; }
            else { return -1,-1,false; }
            continue;
        }
        if it.tag != yjs::TAG_ANY { return -1,-1,false; }
        if fields > 0 { out.push(','); }
        fields++;
        json::format_string(out,key);
        out.push(':');
        if key == "resolved" {
            if reply || (it.any_kind != 120 && it.any_kind != 121) { return -1,-1,false; }
            format(out,it.any_kind == 120);
            seen |= 16;
            continue;
        }
        if it.any_kind != 119 { return -1,-1,false; }
        let value = document_string(doc,i);
        if key == "id" && value == id { seen |= 1; }
        else if key == "author" { seen |= 2; }
        else if key == "date" { seen |= 4; }
        else if key == "text" { seen |= 8; }
        else if key != "actorId" { return -1,-1,false; }
        json::format_string(out,value);
    }
    if reply { out.push('}'); return -1,-1,seen == 15; }
    return replies,order,seen == 31 && replies >= 0 && order >= 0;
}

fn review_comment(doc: const ycrdt::YDoc&, tree: const DocumentTree&, review: DocumentReviews&, rec: ReviewEntry,
                  out: u8[>..]&) -> bool {
    let replies,order,ok = review_message(doc,tree,rec.item,false,out);
    if !ok { return false; }
    let id = ycrdt::map_key(doc,doc.items[rec.item]);
    var i = tree.branches[replies].first;
    while i >= 0 {
        if !review_record(doc,review,i,"comment-reply",id) { return false; }
        i = tree.branches[i].next;
    }
    out.append(",\"replies\":[");
    var comma = false;
    i = tree.branches[order].first;
    while i >= 0 {
        let index = review_order(doc,review,i,"comment-reply",id);
        if index == -1 { return false; }
        if index >= 0 {
            if comma { out.push(','); }
            comma = true;
            let _,_,valid = review_message(doc,tree,review.entries[index].item,true,out);
            if !valid { return false; }
        }
        i = tree.branches[i].next;
    }
    format(out,"],\"detached\":",rec.first < 0,",\"anchors\":[");
    if !review_spans(doc,tree,review,rec,out) { return false; }
    out.push('}');
    return true;
}

fn document_reviews(doc: const ycrdt::YDoc&, ns: const u8[:], tree: const DocumentTree&, out: u8[>..]&) -> const u8[:] {
    var review = DocumentReviews { .. };
    return collect_document_reviews(doc,ns,tree,review,out);
}

fn collect_document_reviews(doc: const ycrdt::YDoc&, ns: const u8[:], tree: const DocumentTree&,
                            review: DocumentReviews&, out: u8[>..]&) -> const u8[:] {
    let decisions = ycrdt::named(ns,"document.change-decisions");
    let order = ycrdt::named(ns,"document.change-decision-order");
    let claims = ycrdt::named(ns,"document.record-claims");
    let comments = ycrdt::named(ns,"document.comments");
    let comment_order = ycrdt::named(ns,"document.comment-order");
    let present = ycrdt::map_index(doc,ycrdt::named(ns,"document.options"),"commentsPresent");
    if present >= 0 && doc.items[present].any_kind != 120 && doc.items[present].any_kind != 121 { return DOCUMENT_INVALID; }
    review.slots.resize(doc.items.len+1,-1);
    for it,i in doc.items {
        if it.deleted || it.parent_client >= 0 { continue; }
        if ycrdt::belongs(it,claims) && !review_claim(doc,review,i) { return DOCUMENT_INVALID; }
        if ycrdt::belongs(it,comments) && !review_record(doc,review,i,"comment","") { return DOCUMENT_INVALID; }
        if ycrdt::belongs(it,decisions) && !review_record(doc,review,i,"change-decision","") { return DOCUMENT_INVALID; }
    }
    for it,i in doc.items {
        if it.deleted || it.parent_client >= 0 { continue; }
        let comment = ycrdt::belongs(it,comment_order);
        if !comment && !ycrdt::belongs(it,order) { continue; }
        let index = review_order(doc,review,i,if comment { "comment" } else { "change-decision" },"");
        if index == -1 { return DOCUMENT_INVALID; }
        if index < 0 { continue; }
        if comment { review.comments.push(index); }
        else { review.decisions.push(index); }
    }
    for mark in tree.marks {
        if !review_mark(doc,tree,review,mark) {
            if starts_with(ycrdt::map_key(doc,doc.items[mark.item]),"documentChange") {
                return "office.collaboration.permission_denied";
            }
            return DOCUMENT_INVALID;
        }
    }
    out.append("],\"comments\":[");
    for i in 0..review.comments.len {
        if i > 0 { out.push(','); }
        let entry = review.entries[review.comments[i]];
        if !review_comment(doc,tree,review,entry,out) { return DOCUMENT_INVALID; }
    }
    if review.used != review.records { return DOCUMENT_INVALID; }
    out.append("],\"suggestions\":[");
    for idx,i in review.suggestions {
        if i > 0 { out.push(','); }
        let entry = review.entries[idx];
        out.append(review.pool[entry.identity..entry.identity+entry.identity_len]);
        out.append(",\"text\":");
        var text: u8[>..] = [];
        var j = entry.first;
        while j >= 0 {
            let piece = review.spans[j].mark;
            text.append(tree.pool[piece.off..piece.off+piece.len]);
            j = review.spans[j].next;
        }
        json::format_string(out,text[..]);
        out.append(",\"placements\":[");
        if !review_spans(doc,tree,review,entry,out) { return DOCUMENT_INVALID; }
        out.push('}');
    }
    out.append("],\"changeDecisions\":[");
    for idx,i in review.decisions {
        if i > 0 { out.push(','); }
        let rec = review.entries[idx];
        let off = out.len;
        if !document_fingerprint(doc,tree,rec.item,out) { return DOCUMENT_INVALID; }
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let claim,err = json::parse(document_string(doc,rec.claim),nodes,decoded);
        if err.len > 0 || session_text(claim,"fingerprint") != out[off..] { return DOCUMENT_INVALID; }
    }
    return "";
}

fn review_claim_json(kind: const u8[:], parent: const u8[:], id: const u8[:], fingerprint: const u8[:],
                     canonical: u8[>..]&) {
    canonical.append("{\"fingerprint\":");
    json::format_string(canonical,fingerprint);
    canonical.append(",\"id\":");
    json::format_string(canonical,id);
    canonical.append(",\"kind\":");
    json::format_string(canonical,kind);
    if parent.len > 0 {
        canonical.append(",\"parentId\":");
        json::format_string(canonical,parent);
    }
    canonical.push('}');
}
