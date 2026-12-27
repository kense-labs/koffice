// Resolve all Word identity changes against one immutable XML tree. Item
// offsets can change after the first splice, but client/clock pairs cannot.
namespace collab;
import std;
import .crdt;
import .containers;
import .yjs_v1;
import .replica_document;

const WORD_STRUCTURE: const u8[:] = "office.collaboration.mutation_structure_conflict";
const WORD_IDENTITY: const u8[:] = "office.collaboration.mutation_identity_conflict";
const WORD_MISSING: const u8[:] = "office.collaboration.mutation_target_missing";
const WORD_MAX_TEXT: i64 = 1048576;

struct WordRotation {
    owner: ycrdt::Container,
    row: bool,
    value: u8[..8],
}

fn next_word_id(id: u8[..8]) -> u8[..8] {
    var next = id;
    if next[..] == "7FFFFFFF" { next.clear(); next.append("00000001"); return next; }
    var i = next.len;
    while i > 0 {
        i--;
        if next[i] == 'F' { next[i] = '0'; continue; }
        next[i] = if next[i] == '9' { 'A' } else { next[i]+1 };
        break;
    }
    return next;
}

fn word_rotation(doc: const ycrdt::YDoc&, node: i64, id: i64, text: i64, row: bool,
                 operations: WordRotation[>..]&) -> bool {
    if id < 0 && text < 0 { return true; }
    let key = document_id(doc,id);
    let current = document_id(doc,text);
    if key.len == 0 || current.len == 0 { return false; }
    operations.push(WordRotation { owner:ycrdt::child(doc.items[node]),row:row,value:next_word_id(current) });
    return true;
}

fn word_ancestors(doc: const ycrdt::YDoc&, tree: const DocumentTree&, node: i64,
                  seen: bool[>..]&, operations: WordRotation[>..]&) -> bool {
    if node < 0 { return true; }
    var parent = tree.branches[node].parent;
    while parent >= 0 {
        if seen[parent] { break; }
        seen[parent] = true;
        if document_string(doc,parent) == "tableRow" {
            let container = ycrdt::child(doc.items[parent]);
            let id = ycrdt::map_index(doc,container,"rowId");
            let text = ycrdt::map_index(doc,container,"rowTextId");
            if !word_rotation(doc,parent,id,text,true,operations) { return false; }
        }
        parent = tree.branches[parent].parent;
    }
    return true;
}

fn apply_word_rotations(doc: ycrdt::YDoc&, operations: const WordRotation[:]) -> bool {
    for op in operations {
        let key = if op.row { "rowTextId" } else { "textId" };
        if !ycrdt::map_string(doc,op.owner,key,op.value[..]) { return false; }
    }
    return true;
}

fn word_target(doc: const ycrdt::YDoc&, tree: const DocumentTree&, id: const u8[:]) -> i64,const u8[:] {
    for p in tree.paragraphs {
        if p.paragraph_id < 0 { continue; }
        let pid = document_id(doc,p.paragraph_id);
        if pid.len == 0 { return -1,DOCUMENT_INVALID; }
    }
    let index = document_paragraph(doc,tree,id);
    if index == -2 { return -1,WORD_IDENTITY; }
    if index < 0 { return -1,WORD_MISSING; }
    return index,"";
}

fn word_container(doc: const ycrdt::YDoc&, tree: const DocumentTree&, node: i64, removing: bool) -> bool {
    let container = tree.branches[node].parent;
    if container < 0 { return false; }
    let list = document_string(doc,container) == "listItem";
    var blocks = 0;
    var child = tree.branches[container].first;
    while child >= 0 {
        let index = child;
        child = tree.branches[index].next;
        let it = doc.items[index];
        if it.has_sub || (removing && index == node) { continue; }
        if it.tag != yjs::TAG_TYPE || it.type_kind != 3 { return false; }
        if list && blocks == 0 && document_string(doc,index) != "paragraph" { return false; }
        blocks++;
    }
    if blocks == 0 || blocks > 1048576 { return false; }
    var current = container;
    while current >= 0 {
        let name = document_string(doc,current);
        var parent = tree.branches[current].parent;
        if name == "documentSection" { return parent < 0; }
        if name == "listItem" {
            let kind = document_string(doc,parent);
            if kind != "bulletList" && kind != "orderedList" { return false; }
            parent = tree.branches[parent].parent;
        } else if name == "tableCell" || name == "tableHeader" {
            if document_string(doc,parent) != "tableRow" { return false; }
            parent = tree.branches[parent].parent;
            if document_string(doc,parent) != "table" { return false; }
            parent = tree.branches[parent].parent;
        } else if name != "blockquote" { return false; }
        current = parent;
    }
    return false;
}
