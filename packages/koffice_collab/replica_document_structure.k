// Structural Word edits verify the observed element and its owner before
// changing a shared sequence. All IDs in the payload belong to the caller.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .xml_items;
import .yjs_v1;
import .session_model;
import .markdown_mutation;
import .replica_document;
import .replica_document_identity;

fn structure_fields(action: const u8[:]) -> const u8[:] {
    if action == "document-insert-paragraph" { return "type anchorParagraphId position paragraphId textId text"; }
    if action == "document-delete-paragraph" || action == "document-delete-list-item" {
        return "type paragraphId expectedTextId expectedText";
    }
    if action == "document-insert-list-item" { return "type anchorParagraphId expectedTextId position paragraphId textId text"; }
    if action == "document-insert-section" {
        return "type anchorSectionId expectedParagraphId expectedTextId position sectionId paragraphId textId text";
    }
    if action == "document-delete-section" { return "type sectionId paragraphId expectedTextId expectedText"; }
    if action == "document-insert-table-row" {
        return "type anchorRowId expectedRowTextId position rowId rowTextId paragraphId textId text";
    }
    if action == "document-delete-table-row" { return "type rowId expectedRowTextId paragraphId expectedTextId expectedText"; }
    return "";
}

fn structure_parameters(item: json::Node?, keys: const u8[:]) -> bool {
    if !session_members(item,keys) { return false; }
    for key in split(keys,' ') {
        let value,ok = json::as_string(json::member(item,key));
        if !ok || (key == "position" && value != "before" && value != "after") { return false; }
    }
    return true;
}

fn valid_section_id(value: const u8[:]) -> bool {
    if value.len < 1 || value.len > 128 { return false; }
    for c,i in value {
        if (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') { continue; }
        if i == 0 || (c != '-' && c != '_') { return false; }
    }
    return true;
}

fn structure_input(item: json::Node?, action: const u8[:]) -> const u8[:] {
    for key in split(structure_fields(action),' ') {
        if key == "text" || key == "expectedText" {
            if grapheme::utf16_len(session_text(item,key)) > WORD_MAX_TEXT { return MUTATION_TOO_LARGE; }
        } else if key == "sectionId" || key == "anchorSectionId" {
            if !valid_section_id(session_text(item,key)) { return INVALID_MUTATION; }
        } else if key != "type" && key != "position" {
            let value = session_text(item,key);
            let canonical = canonical_document_id(value);
            if canonical.len == 0 || canonical[..] != value { return INVALID_MUTATION; }
        }
    }
    let id = session_text(item,"paragraphId");
    if id == session_text(item,"anchorParagraphId") || id == session_text(item,"expectedParagraphId") ||
       (action == "document-insert-section" && session_text(item,"sectionId") == session_text(item,"anchorSectionId")) ||
       (action == "document-insert-table-row" && session_text(item,"rowId") == session_text(item,"anchorRowId")) {
        return INVALID_MUTATION;
    }
    return "";
}

fn block_attribute(doc: const ycrdt::YDoc&, tree: const DocumentTree&, node: i64, name: const u8[:]) -> i64 {
    var child = tree.branches[node].first;
    while child >= 0 {
        let it = doc.items[child];
        if it.has_sub && ycrdt::map_key(doc,it) == name { return child; }
        child = tree.branches[child].next;
    }
    return -1;
}

fn structural_match(doc: const ycrdt::YDoc&, tree: const DocumentTree&, item: json::Node?,
                    section: bool, insert: bool) -> i64,const u8[:] {
    let current_key = if section { "sectionId" } else { "rowId" };
    let anchor = if section { "anchorSectionId" } else { "anchorRowId" };
    let wanted = session_text(item,if insert { anchor } else { current_key });
    let created = if insert { session_text(item,current_key) } else { "" };
    var index = -1;
    var duplicate = false;
    for node in tree.elements {
        let tag = document_string(doc,node);
        var matched = false;
        if section {
            if tree.branches[node].parent >= 0 { continue; }
            if tag != "documentSection" { return -1,WORD_STRUCTURE; }
            let key = block_attribute(doc,tree,node,"id");
            if key < 0 { continue; }
            let id = document_string(doc,key);
            if !valid_section_id(id) { return -1,DOCUMENT_INVALID; }
            if id == created { duplicate = true; }
            matched = id == wanted;
        } else {
            if tag != "tableRow" { continue; }
            let key = block_attribute(doc,tree,node,"rowId");
            if key < 0 { continue; }
            let id = document_id(doc,key);
            if id.len == 0 { return -1,DOCUMENT_INVALID; }
            if id[..] == created { duplicate = true; }
            matched = id[..] == wanted;
        }
        if !matched { continue; }
        if index >= 0 { return -1,WORD_IDENTITY; }
        index = node;
    }
    if index < 0 { return -1,WORD_MISSING; }
    if duplicate { return -1,WORD_IDENTITY; }
    if !section {
        let tid = document_id(doc,block_attribute(doc,tree,index,"rowTextId"));
        if tid.len == 0 { return -1,DOCUMENT_INVALID; }
        if tid[..] != session_text(item,"expectedRowTextId") { return -1,MATCH_CONFLICT; }
        let table = tree.branches[index].parent;
        if document_string(doc,table) != "table" || !word_container(doc,tree,table,false) { return -1,WORD_STRUCTURE; }
    }
    return index,"";
}

fn block_children(doc: const ycrdt::YDoc&, tree: const DocumentTree&, index: i64) -> i64,i64 {
    var first = -1;
    var amount = 0;
    var child = tree.branches[index].first;
    while child >= 0 {
        if !doc.items[child].has_sub {
            if first < 0 { first = child; }
            amount++;
        }
        child = tree.branches[child].next;
    }
    return first,amount;
}

fn structural_paragraph(doc: const ycrdt::YDoc&, tree: const DocumentTree&, item: json::Node?,
                        insert: bool, list: bool) -> i64,const u8[:] {
    let id = session_text(item,if insert { "anchorParagraphId" } else { "paragraphId" });
    let index,issue = word_target(doc,tree,id);
    if issue.len > 0 { return -1,issue; }
    let p = tree.paragraphs[index];
    if !p.block_node || !word_container(doc,tree,p.item,false) { return -1,WORD_STRUCTURE; }
    if !list { return p.item,""; }
    let tid = document_id(doc,p.text_id);
    if tid.len == 0 { return -1,DOCUMENT_INVALID; }
    if tid[..] != session_text(item,"expectedTextId") { return -1,MATCH_CONFLICT; }
    let owner = tree.branches[p.item].parent;
    if document_string(doc,owner) != "listItem" || document_string(doc,p.item) != "paragraph" {
        return -1,WORD_STRUCTURE;
    }
    let first,_ = block_children(doc,tree,owner);
    if first != p.item { return -1,WORD_STRUCTURE; }
    return owner,"";
}

fn deletable_block(doc: const ycrdt::YDoc&, tree: const DocumentTree&, item: json::Node?,
                   node: i64, paragraph: bool, row: bool) -> const u8[:] {
    var target = node;
    if row {
        let cell,cells = block_children(doc,tree,target);
        let tag = document_string(doc,cell);
        if cells != 1 || (tag != "tableCell" && tag != "tableHeader") { return WORD_STRUCTURE; }
        target = cell;
    }
    if !paragraph {
        let element,blocks = block_children(doc,tree,target);
        if blocks != 1 { return WORD_STRUCTURE; }
        target = element;
    }
    if document_string(doc,target) != "paragraph" { return WORD_STRUCTURE; }
    for p in tree.paragraphs {
        if p.item != target { continue; }
        if p.paragraph_id < 0 || p.text_id < 0 { return WORD_STRUCTURE; }
        let pid = document_id(doc,p.paragraph_id);
        let tid = document_id(doc,p.text_id);
        if pid.len == 0 || tid.len == 0 { return DOCUMENT_INVALID; }
        if pid[..] != session_text(item,"paragraphId") || tid[..] != session_text(item,"expectedTextId") {
            return MATCH_CONFLICT;
        }
        if p.objects || p.review || p.end_utf16 > WORD_MAX_TEXT { return WORD_STRUCTURE; }
        if tree.pool[p.off..p.off+p.len] != session_text(item,"expectedText") { return MATCH_CONFLICT; }
        if paragraph && !word_container(doc,tree,target,true) { return WORD_STRUCTURE; }
        return "";
    }
    return WORD_STRUCTURE;
}

fn insert_word_block(doc: ycrdt::YDoc&, owner: ycrdt::Container, offset: i64, tag: const u8[:],
                     item: json::Node?) -> bool {
    var parent = owner;
    var index = offset;
    if tag != "paragraph" {
        let element,created = ycrdt::insert_xml_element(doc,owner,offset,tag);
        if !created { return false; }
        parent = element;
        index = 0;
        if tag == "documentSection" {
            if !ycrdt::map_string(doc,element,"id",session_text(item,"sectionId")) { return false; }
        } else if tag == "tableRow" {
            if !ycrdt::map_string(doc,element,"rowId",session_text(item,"rowId")) ||
               !ycrdt::map_string(doc,element,"rowTextId",session_text(item,"rowTextId")) { return false; }
            let cell,ok = ycrdt::insert_xml_element(doc,element,0,"tableCell");
            if !ok { return false; }
            parent = cell;
        }
    }
    let paragraph,created = ycrdt::insert_xml_element(doc,parent,index,"paragraph");
    if !created || !ycrdt::map_string(doc,paragraph,"paragraphId",session_text(item,"paragraphId")) ||
       !ycrdt::map_string(doc,paragraph,"textId",session_text(item,"textId")) { return false; }
    let value = session_text(item,"text");
    if value.len == 0 { return true; }
    let text = ycrdt::append_xml_text(doc,paragraph);
    return ycrdt::text_splice(doc,text,0,0,value,true);
}

fn change_word_structure(doc: ycrdt::YDoc&, ns: const u8[:], tree: const DocumentTree&, item: json::Node?,
                         action: const u8[:]) -> const u8[:] {
    let issue = structure_input(item,action);
    if issue.len > 0 { return issue; }
    let insert = starts_with(action,"document-insert-");
    let paragraph = ends_with(action,"-paragraph");
    let list = ends_with(action,"-list-item");
    let section = ends_with(action,"-section");
    let row = ends_with(action,"-table-row");
    let tag = if section { "documentSection" } else if list { "listItem" } else if row { "tableRow" } else { "paragraph" };
    var node = -1;
    if section || row {
        let anchor,err = structural_match(doc,tree,item,section,insert);
        if err.len > 0 { return err; }
        node = anchor;
    } else {
        let anchor,err = structural_paragraph(doc,tree,item,insert,list);
        if err.len > 0 { return err; }
        node = anchor;
    }
    if insert && section {
        let observed,err = word_target(doc,tree,session_text(item,"expectedParagraphId"));
        if err.len > 0 { return err; }
        let p = tree.paragraphs[observed];
        let tid = document_id(doc,p.text_id);
        if tid.len == 0 { return DOCUMENT_INVALID; }
        if tid[..] != session_text(item,"expectedTextId") { return MATCH_CONFLICT; }
        var parent = tree.branches[p.item].parent;
        while parent >= 0 && document_string(doc,parent) != "documentSection" { parent = tree.branches[parent].parent; }
        if parent != node { return WORD_STRUCTURE; }
    }
    let parent = tree.branches[node].parent;
    let owner = if section { ycrdt::named(ns,"document.content") } else { ycrdt::child(doc.items[parent]) };
    var count = 0;
    var index = -1;
    for it,i in doc.items {
        if it.deleted || it.has_sub || !ycrdt::belongs(it,owner) { continue; }
        if (!insert || section) && !paragraph && (it.type_kind != 3 || document_string(doc,i) != tag) {
            return WORD_STRUCTURE;
        }
        if node == i { index = count; }
        count++;
    }
    if index < 0 { return WORD_STRUCTURE; }
    if insert {
        if document_paragraph(doc,tree,session_text(item,"paragraphId")) != -1 { return WORD_IDENTITY; }
        if count >= 1048576 { return MUTATION_TOO_LARGE; }
        if session_text(item,"position") == "after" { index++; }
    } else {
        if !paragraph && count <= 1 { return WORD_STRUCTURE; }
        let err = deletable_block(doc,tree,item,node,paragraph,row);
        if err.len > 0 { return err; }
    }
    var seen: bool[>..] = [];
    seen.resize(doc.items.len,false);
    var ancestors: WordRotation[>..] = [];
    if !word_ancestors(doc,tree,node,seen,ancestors) { return DOCUMENT_INVALID; }
    let target = ycrdt::child(doc.items[node]);
    if insert {
        if !insert_word_block(doc,owner,index,tag,item) { return WORD_STRUCTURE; }
    } else if !ycrdt::delete_shared_type(doc,target) { return WORD_STRUCTURE; }
    if !apply_word_rotations(doc,ancestors[..]) { return DOCUMENT_INVALID; }
    return "";
}
