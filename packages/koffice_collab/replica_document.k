// One XML traversal supplies projection, search and the mutation anchors.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .yjs_v1;
import .replica;
import .markdown_mutation;
import .session_model;
import .replica_document_reviews;

const DOCUMENT_INVALID: const u8[:] = "office.collaboration.content_invalid";
const DOCUMENT_LARGE: const u8[:] = "office.collaboration.projection_too_large";

struct DocumentParagraph {
    item: i64 = -1,
    paragraph_id: i64 = -1,
    text_id: i64 = -1,
    first: i64 = 0,
    count: i64 = 0,
    off: i64 = 0,
    len: i64 = 0,
    start_utf16: i64 = 0,
    end_utf16: i64 = 0,
    replaceable: bool = false,
    objects: bool = false,
    review: bool = false,
    block_node: bool = false,
    cursor: i64 = 0,
}

struct DocumentText {
    item: i64,
    off: i64,
    len: i64,
    paragraph: i64,
    embedded: bool = false,
}

struct DocumentMark {
    item: i64,
    text: i64,
    off: i64,
    len: i64,
    paragraph_start: i64,
    start: i64,
    end: i64,
}

struct DocumentBranch {
    parent: i64 = -1,
    first: i64 = -1,
    next: i64 = -1,
    chain: i64 = -1,
}

root struct DocumentTree {
    elements: i64[>..] = [],
    paragraphs: DocumentParagraph[>..] = [],
    texts: DocumentText[>..] = [],
    pool: u8[>..] = [],
    branches: DocumentBranch[>..] = [],
    marks: DocumentMark[>..] = [],
    marks_overflow: bool = false,
}

fn document_string(doc: const ycrdt::YDoc&, i: i64) -> const u8[:] {
    if i < 0 { return ""; }
    let it = doc.items[i];
    if it.tag == yjs::TAG_ANY && it.any_kind != 119 { return ""; }
    return doc.val_pool[it.val_off..it.val_off+it.val_len];
}

fn document_id(doc: const ycrdt::YDoc&, i: i64) -> u8[..8] {
    var result: u8[..8] = "";
    if i < 0 || doc.items[i].tag != yjs::TAG_ANY { return result; }
    return canonical_document_id(document_string(doc,i));
}

fn canonical_document_id(value: const u8[:]) -> u8[..8] {
    var result: u8[..8] = "";
    let raw = trim(value);
    if raw.len != 8 || raw[0] > '7' || raw == "00000000" { return result; }
    for c in raw {
        if (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') { result.push(c); }
        else if c >= 'a' && c <= 'f' { result.push(c-32); }
        else { result.clear(); break; }
    }
    return result;
}

fn document_paragraph(doc: const ycrdt::YDoc&, tree: const DocumentTree&, id: const u8[:]) -> i64 {
    var found = -1;
    for p,i in tree.paragraphs {
        let canonical = document_id(doc,p.paragraph_id);
        if canonical.len == 0 || canonical[..] != id { continue; }
        if found >= 0 { return -2; }
        found = i;
    }
    return found;
}

// Items from different clients can be interleaved. Link direct children in
// integrated Yjs order, without requiring the parent to precede the child.
fn document_index(doc: const ycrdt::YDoc&, ns: const u8[:], tree: DocumentTree&) -> i64 {
    let content = ycrdt::named(ns,"document.content");
    let n = doc.items.len + 1;
    var buckets: i64[>..] = [];
    buckets.resize(n,-1);
    for it,i in doc.items {
        tree.branches.push(DocumentBranch { .. });
        if !it.deleted && it.tag == yjs::TAG_TYPE {
            let slot = (it.client%n+it.clock%n)%n;
            tree.branches[i].chain = buckets[slot];
            buckets[slot] = i;
        }
    }
    var first = -1;
    var i = doc.items.len;
    while i > 0 {
        i--;
        let it = doc.items[i];
        if it.deleted { continue; }
        if it.parent_client < 0 {
            if ycrdt::belongs(it,content) && !it.has_sub {
                tree.branches[i].next = first;
                first = i;
            }
            continue;
        }
        var p = buckets[(it.parent_client%n+it.parent_clock%n)%n];
        while p >= 0 && !ycrdt::belongs(it,ycrdt::child(doc.items[p])) { p = tree.branches[p].chain; }
        if p < 0 { continue; }
        tree.branches[i].parent = p;
        tree.branches[i].next = tree.branches[p].first;
        tree.branches[p].first = i;
    }
    return first;
}

fn document_read_text(doc: const ycrdt::YDoc&, tree: DocumentTree&, p: DocumentParagraph&, index: i64) {
    let off = tree.pool.len;
    var embedded = false;
    var cursor = 0;
    var active: i64[>..] = [];
    var i = tree.branches[index].first;
    while i >= 0 {
        let item = i;
        i = tree.branches[i].next;
        let it = doc.items[item];
        if it.has_sub { continue; }
        if it.tag == yjs::TAG_FORMAT {
            let key = ycrdt::map_key(doc,it);
            let sep = find(key,"--");
            let name = if sep < 0 { key } else { key[..sep] };
            if name != "documentChange" && name != "documentComment" { continue; }
            for prior,j in active {
                if ycrdt::map_key(doc,doc.items[prior]) == key {
                    active[j] = active[active.len-1];
                    active.pop();
                    break;
                }
            }
            if trim(document_string(doc,item)) != "null" { active.push(item); }
        } else {
            let len = if it.tag == yjs::TAG_STRING { it.val_len } else { 0 };
            let width = if it.tag == yjs::TAG_STRING { grapheme::utf16_len(document_string(doc,item)) } else { 1 };
            if active.len > 0 {
                p.review = true;
                for mark in active {
                    if tree.marks.len >= 1048576 { tree.marks_overflow = true; break; }
                    tree.marks.push(DocumentMark { item:mark,text:tree.texts.len,off:tree.pool.len,len:len,
                        paragraph_start:p.cursor+cursor,start:cursor,end:cursor+width });
                }
            }
            cursor += width;
            if it.tag == yjs::TAG_STRING { tree.pool.append(document_string(doc,item)); }
            else { p.objects = true; embedded = true; }
        }
    }
    tree.texts.push(DocumentText { item:index,off:off,len:tree.pool.len-off,paragraph:tree.paragraphs.len,embedded:embedded });
    p.count++;
    p.cursor += cursor;
}

fn document_block(doc: const ycrdt::YDoc&, tree: DocumentTree&, index: i64) {
    let tag = document_string(doc,index);
    var p = DocumentParagraph { item:index,first:tree.texts.len,off:tree.pool.len,
        block_node:tag == "paragraph" || tag == "heading" || tag == "documentCaption",.. };
    var i = tree.branches[index].first;
    if doc.items[index].type_kind == 6 {
        p.item = -1;
        document_read_text(doc,tree,p,index);
        i = -1;
    }
    while i >= 0 {
        let it = doc.items[i];
        if it.has_sub {
            let key = ycrdt::map_key(doc,it);
            if key == "paragraphId" { p.paragraph_id = i; }
            if key == "textId" { p.text_id = i; }
        } else if it.tag == yjs::TAG_TYPE && it.type_kind == 6 {
            document_read_text(doc,tree,p,i);
        } else { p.objects = true; p.cursor++; }
        i = tree.branches[i].next;
    }
    if !p.block_node && p.count == 0 && p.paragraph_id < 0 { return; }
    p.len = tree.pool.len-p.off;
    p.end_utf16 = grapheme::utf16_len(tree.pool[p.off..]);
    p.replaceable = tag == "paragraph" && p.paragraph_id >= 0 && p.text_id >= 0 &&
        p.count <= 1 && !p.objects && !p.review;
    tree.paragraphs.push(p);
}

fn document_tree(doc: const ycrdt::YDoc&, ns: const u8[:], tree: DocumentTree&) -> const u8[:] {
    tree.elements.clear();
    tree.paragraphs.clear();
    tree.texts.clear();
    tree.pool.clear();
    tree.branches.clear();
    tree.marks.clear();
    tree.marks_overflow = false;
    var next = document_index(doc,ns,tree);
    var pending: i64[..65] = [];
    while next >= 0 || pending.len > 0 {
        if next < 0 {
            let last = pending[pending.len-1]; pending.pop();
            next = last;
            continue;
        }
        let i = next;
        let it = doc.items[i];
        next = tree.branches[i].next;
        if it.has_sub || it.tag != yjs::TAG_TYPE { continue; }
        if it.type_kind == 6 {
            if tree.branches[i].parent < 0 { document_block(doc,tree,i); }
            continue;
        }
        if it.type_kind != 3 && it.type_kind != 4 { continue; }
        if it.type_kind == 3 { tree.elements.push(i); }
        document_block(doc,tree,i);
        if tree.marks_overflow || tree.pool.len > MAX_MESSAGE || tree.paragraphs.len > 1048576 { return DOCUMENT_LARGE; }
        if pending.len >= 65 { return DOCUMENT_INVALID; }
        pending.push(next);
        next = tree.branches[i].first;
    }
    return "";
}

fn document_ids(doc: const ycrdt::YDoc&, p: DocumentParagraph, canonical: bool, out: u8[>..]&) -> bool {
    if canonical && (p.paragraph_id < 0) != (p.text_id < 0) { return false; }
    for i in 0..2 {
        let index = if i == 0 { p.paragraph_id } else { p.text_id };
        if index < 0 { continue; }
        let value = document_id(doc,index);
        if canonical && value.len == 0 { return false; }
        if !canonical && (doc.items[index].tag != yjs::TAG_ANY || doc.items[index].any_kind != 119) { continue; }
        out.append(if i == 0 { ",\"paragraphId\":" } else { ",\"textId\":" });
        if canonical { json::format_string(out,value[..]); }
        else { json::format_string(out,document_string(doc,index)); }
    }
    return true;
}

fn find_document(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], limit: i64,
                 out: u8[>..]&, total: i64&) -> const u8[:] {
    total = 0;
    if needle.len == 0 { return INVALID_MUTATION; }
    if limit <= 0 { return "office.collaboration.find_limit_invalid"; }
    var tree = DocumentTree { .. };
    let err = document_tree(doc,ns,tree);
    if err.len > 0 { return err; }
    var matches: u8[>..] = [];
    var hits: MatchPosition[>..] = [];
    for t in tree.texts {
        hits.clear();
        let count = text_positions(tree.pool[t.off..t.off+t.len],needle,min(limit,MAX_MATCHES)-total,hits);
        for hit,j in hits {
            if total+j > 0 { matches.push(','); }
            format(matches,"{\"occurrence\":",total+j+1,",\"text\":");
            json::format_string(matches,needle);
            document_ids(doc,tree.paragraphs[t.paragraph],false,matches);
            format(matches,",\"indexUtf16\":",hit.index_utf16,"}");
            if matches.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
        }
        total = min(MAX_MATCHES,total+count);
        if total >= MAX_MATCHES { break; }
    }
    out.append("{\"search\":");
    json::format_string(out,needle);
    format(out,",\"matchCount\":",total,",\"truncated\":",total > limit,",\"matches\":[");
    out.append(matches[..]);
    out.append("]}");
    return "";
}

fn document_project_block(doc: const ycrdt::YDoc&, tree: const DocumentTree&, p: DocumentParagraph,
                          ordinal: i64, out: u8[>..]&) -> bool {
    if ordinal > 1 { out.push(','); }
    format(out,"{\"ordinal\":",ordinal,",\"nodeType\":");
    json::format_string(out,document_string(doc,p.item));
    if !document_ids(doc,p,true,out) { return false; }
    out.append(",\"containerPath\":[");
    var path: i64[..64] = [];
    var i = tree.branches[p.item].parent;
    while i >= 0 && doc.items[i].type_kind == 3 {
        if path.len == 64 { return false; }
        path.push(i);
        i = tree.branches[i].parent;
    }
    var j = path.len;
    while j > 0 {
        if j < path.len { out.push(','); }
        j--;
        json::format_string(out,document_string(doc,path[j]));
    }
    out.append("],\"text\":");
    json::format_string(out,tree.pool[p.off..p.off+p.len]);
    format(out,",\"startUtf16\":",p.start_utf16,",\"endUtf16\":",p.end_utf16,
        ",\"replaceable\":",p.replaceable,",\"hasInlineObjects\":",p.objects,
        ",\"hasReviewMarks\":",p.review,"}");
    return true;
}

fn project_document(doc: const ycrdt::YDoc&, ns: const u8[:], out: u8[>..]&) -> const u8[:] {
    var tree = DocumentTree { .. };
    let err = document_tree(doc,ns,tree);
    if err.len > 0 { return err; }
    var text: u8[>..] = [];
    var blocks: u8[>..] = [];
    var count = 0;
    for p in tree.paragraphs {
        if !p.block_node { continue; }
        count++;
        if text.len > 0 { text.push('\n'); }
        text.append(tree.pool[p.off..p.off+p.len]);
        if !document_project_block(doc,tree,p,count,blocks) { return DOCUMENT_INVALID; }
        if text.len > MAX_MESSAGE || blocks.len > MAX_MESSAGE { return DOCUMENT_LARGE; }
    }
    if count == 0 { return DOCUMENT_INVALID; }
    let options = ycrdt::named(ns,"document.options");
    let color = ycrdt::map_index(doc,options,"pageColor");
    let tracking = ycrdt::map_index(doc,options,"trackChanges");
    if color >= 0 && (doc.items[color].tag != yjs::TAG_ANY || doc.items[color].any_kind != 119) { return DOCUMENT_INVALID; }
    if tracking >= 0 && (doc.items[tracking].tag != yjs::TAG_ANY ||
       (doc.items[tracking].any_kind != 120 && doc.items[tracking].any_kind != 121)) { return DOCUMENT_INVALID; }
    let review_error = document_reviews(doc,ns,tree,blocks);
    if review_error.len > 0 { return review_error; }
    blocks.append("],\"pageColor\":");
    if color < 0 { blocks.append("null"); }
    else { json::format_string(blocks,document_string(doc,color)); }
    blocks.append(",\"trackChanges\":");
    if tracking < 0 { blocks.append("null"); }
    else { format(blocks,doc.items[tracking].any_kind == 120); }
    out.append("{\"kind\":\"document\",\"plainText\":");
    json::format_string(out,text[..]);
    out.append(",\"paragraphs\":[");
    out.append(blocks[..]);
    out.push('}');
    return "";
}
