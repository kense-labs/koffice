namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .replica;
import .replica_value;
import .session_model;
import .markdown_mutation;
import .replica_presentation;
import .replica_presentation_json;
import .replica_presentation_order;
import .replica_presentation_group;
import .replica_presentation_claims;

fn scene_parameter(input: json::Node?, key: const u8[:], optional: bool = false) -> bool {
    if optional && !session_present(input,key) { return true; }
    let _,ok = json::as_string(json::member(input,key));
    return ok;
}

fn scene_object_parameters(input: json::Node?, action: const u8[:]) -> bool {
    if action == "presentation-move-slide" {
        return session_members(input,"type slideId expectedAfterSlideId afterSlideId") && scene_parameter(input,"slideId") &&
            scene_parameter(input,"expectedAfterSlideId",true) && scene_parameter(input,"afterSlideId",true);
    }
    if !scene_parameter(input,"containerId") || !session_present(input,"containerKind") { return false; }
    if action == "presentation-set-group" {
        return session_members(input,"type containerId containerKind members") && scene_group_parameters(json::member(input,"members"),false);
    }
    if action == "presentation-set-background" {
        return session_members(input,"type containerId containerKind expectedBackground nextBackground") &&
               scene_parameter(input,"expectedBackground",true) && scene_parameter(input,"nextBackground",true);
    }
    if action == "presentation-create-element" {
        return session_members(input,"type containerId containerKind element afterElementId") &&
               json::member(input,"element") != null && scene_parameter(input,"afterElementId",true);
    }
    if action == "presentation-delete-element" {
        return session_members(input,"type containerId containerKind expectedElement") && json::member(input,"expectedElement") != null;
    }
    if !scene_parameter(input,"elementId") { return false; }
    if action == "presentation-update-element" {
        return session_members(input,"type containerId containerKind elementId expectedElement nextElement") &&
               json::member(input,"expectedElement") != null && json::member(input,"nextElement") != null;
    }
    return action == "presentation-move-element" &&
           session_members(input,"type containerId containerKind elementId expectedAfterElementId afterElementId") &&
           scene_parameter(input,"afterElementId",true) && scene_parameter(input,"expectedAfterElementId",true);
}

fn scene_input(node: json::Node?, id: const u8[:], canonical: u8[>..]&) -> bool {
    return record_identifier(id,256) && !json::member(node,"tombstone") && !json::member(node,"textFragment") &&
           scene_valid(node,id) && scene_canonical(node,canonical) && canonical.len <= SCENE_BYTES;
}

fn create_scene_element(doc: ycrdt::YDoc&, ns: const u8[:], records: ycrdt::Container, order: ycrdt::Container,
                        input: json::Node?, element: json::Node?, id: const u8[:], current: json::Node?,
                        fingerprint: const u8[:]) -> const u8[:] {
    guard element else { return INVALID_MUTATION; }
    let kind = session_text(input,"containerKind");
    let container = session_text(input,"containerId");
    let anchor = session_text(input,"afterElementId");
    if session_present(input,"afterElementId") && !record_identifier(anchor,256) { return INVALID_MUTATION; }
    let claims = ycrdt::named(ns,"presentation.record-claims");
    let exists,compatible = scene_claim_exists(doc,claims,kind,container,id,fingerprint);
    if !compatible { return MATCH_CONFLICT; }
    if current { return if json_equal(current,element) { "" } else { MATCH_CONFLICT }; }
    var position = ScenePosition { .. };
    if anchor.len > 0 {
        let issue = scene_position(doc,records,order,id,anchor,position);
        if issue.len > 0 { return issue; }
    }
    let record,added = ycrdt::map_type(doc,records,id,1);
    if !added { return SCENE_INVALID; }
    json::each(element) { field =>
        if !ycrdt::map_json(doc,record,field.key,field) { return INVALID_MUTATION; }
    }
    if !ycrdt::array_insert(doc,order,position.destination,id) { return SCENE_INVALID; }
    if !exists {
        var encoded: u8[>..] = [];
        encode_scene_claim(kind,container,id,fingerprint,encoded);
        if !ycrdt::array_push(doc,claims,encoded[..]) { return SCENE_INVALID; }
    }
    return "";
}

// Treat each top-level property as an independent optimistic edit. This
// allows a geometry change to survive a text edit made by another peer.
fn scene_patch(doc: ycrdt::YDoc&, record: ycrdt::Container, fragment: ycrdt::Container,
               before: json::Node?, next: json::Node?, current: json::Node?) -> const u8[:] {
    guard before else { return INVALID_MUTATION; }
    guard next else { return INVALID_MUTATION; }
    if session_text(before,"type") != session_text(current,"type") { return MATCH_CONFLICT; }
    json::each(before) { field =>
        let live = json::member(current,field.key);
        if !json::member(next,field.key) && live && !json_equal(live,field) { return MATCH_CONFLICT; }
    }
    json::each(next) { field =>
        let old = json::member(before,field.key);
        let live = json::member(current,field.key);
        if !json_equal(old,field) && !json_equal(live,field) && !json_equal(old,live) { return MATCH_CONFLICT; }
    }
    json::each(before) { field =>
        if !json::member(next,field.key) && !ycrdt::map_delete(doc,record,field.key) { return SCENE_INVALID; }
    }
    json::each(next) { field =>
        if !json_equal(json::member(before,field.key),field) && !json_equal(json::member(current,field.key),field) {
            if field.key == "text" && fragment.client >= 0 {
                let count = grapheme::utf16_len(session_text(current,"text"));
                if !ycrdt::text_splice(doc,fragment,0,count,session_text(next,"text")) { return SCENE_INVALID; }
            }
            if !ycrdt::map_json(doc,record,field.key,field) { return INVALID_MUTATION; }
        }
    }
    return "";
}

fn scene_object_change(doc: ycrdt::YDoc&, ns: const u8[:], input: json::Node?) -> const u8[:] {
    let action = session_text(input,"type");
    if action == "presentation-move-slide" {
        return scene_move(doc,ycrdt::named(ns,"presentation.slides"),ycrdt::named(ns,"presentation.slide-order"),input,true);
    }
    let container = session_text(input,"containerId");
    if !record_identifier(container,256) { return INVALID_MUTATION; }
    let name = str("presentation.",session_text(input,"containerKind"),"s");
    let page = ycrdt::map_index(doc,ycrdt::named(ns,name[..]),container);
    if page < 0 { return MATCH_CONFLICT; }
    let parent = ycrdt::child(doc.items[page]);
    if !scene_type(doc,page,1) || scene_string(doc,ycrdt::map_index(doc,parent,"id")) != container { return SCENE_INVALID; }
    if action == "presentation-set-background" { return scene_background(doc,parent,input); }
    let entries = ycrdt::map_index(doc,parent,"elements");
    let sequence = ycrdt::map_index(doc,parent,"elementOrder");
    if !scene_type(doc,entries,1) || !scene_type(doc,sequence,0) { return SCENE_INVALID; }
    let records = ycrdt::child(doc.items[entries]);
    let order = ycrdt::child(doc.items[sequence]);
    if action == "presentation-set-group" { return scene_group(doc,records,json::member(input,"members")); }
    if action == "presentation-move-element" { return scene_move(doc,records,order,input,false); }
    let create = action == "presentation-create-element";
    let expected = json::member(input,if create { "element" } else { "expectedElement" });
    let id = session_text(expected,"id");
    var fp: u8[>..] = [];
    if !scene_input(expected,id,fp) { return INVALID_MUTATION; }
    let next = json::member(input,"nextElement");
    if action == "presentation-update-element" {
        var proposed: u8[>..] = [];
        if session_text(input,"elementId") != id || !scene_input(next,id,proposed) ||
           session_text(expected,"type") != session_text(next,"type") { return INVALID_MUTATION; }
    }
    let idx = ycrdt::map_index(doc,records,id);
    if idx < 0 {
        if !create { return MATCH_CONFLICT; }
        return create_scene_element(doc,ns,records,order,input,expected,id,null,fp[..]);
    }
    let record = ycrdt::child(doc.items[idx]);
    let deleted = ycrdt::map_index(doc,record,"tombstone") >= 0;
    if deleted && action != "presentation-delete-element" { return MATCH_CONFLICT; }
    var bytes: u8[>..] = [];
    var text = -1;
    if !scene_record(doc,idx,bytes,text) { return SCENE_INVALID; }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let current,err = json::parse(bytes[..],nodes,buf);
    if err.len > 0 || !scene_valid(current,id) { return SCENE_INVALID; }
    if create { return create_scene_element(doc,ns,records,order,input,expected,id,current,fp[..]); }
    if action == "presentation-delete-element" {
        if !json_equal(current,expected) { return MATCH_CONFLICT; }
        if deleted { return ""; }
        var flags: json::Node[>..] = [];
        var scratch: u8[>..] = [];
        let yes,_ = json::parse("true",flags,scratch);
        if !ycrdt::map_json(doc,record,"tombstone",yes) || !ycrdt::array_remove_string(doc,order,id) { return SCENE_INVALID; }
        return "";
    }
    let fragment = if text < 0 { ycrdt::Container { .. } } else { ycrdt::child(doc.items[text]) };
    return scene_patch(doc,record,fragment,expected,next,current);
}
