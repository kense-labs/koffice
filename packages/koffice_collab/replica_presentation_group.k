namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .replica;
import .replica_value;
import .session_model;
import .markdown_mutation;
import .replica_presentation;

fn scene_path_size(path: json::Node?, validate_ids: bool) -> i64 {
    guard path else { return -1; }
    match path.val {
        Arr a => {
            json::each(path) { item =>
                let id,ok = json::as_string(item);
                if !ok || (validate_ids && !record_identifier(id,256)) { return -1; }
            }
            return a.count;
        },
        _ => { return -1; },
    }
}

fn scene_group_parameters(members: json::Node?, check_values: bool) -> bool {
    guard members else { return false; }
    match members.val {
        Arr a => { if check_values && (a.count < 1 || a.count > 64) { return false; } },
        _ => { return false; },
    }
    json::each(members) { member =>
        if !session_members(member,"elementId expectedGroupIds nextGroupIds") { return false; }
        let id,ok = json::as_string(json::member(member,"elementId"));
        if !ok { return false; }
        for key in split("expectedGroupIds nextGroupIds",' ') {
            let count = scene_path_size(json::member(member,key),check_values);
            if count < 0 || (check_values && count > 8) { return false; }
        }
        if check_values {
            if !record_identifier(id,256) { return false; }
            var matches = 0;
            json::each(members) { other =>
                if session_text(other,"elementId") == id { matches++; }
            }
            if matches != 1 { return false; }
        }
    }
    return true;
}

fn scene_group(doc: ycrdt::YDoc&, records: ycrdt::Container, members: json::Node?) -> const u8[:] {
    guard members else { return INVALID_MUTATION; }
    if !scene_group_parameters(members,true) { return INVALID_MUTATION; }
    var targets: ycrdt::Container[>..] = [];
    var changed = false;
    json::each(members) { member =>
        let id = session_text(member,"elementId");
        let idx = ycrdt::map_index(doc,records,id);
        if idx < 0 { return MATCH_CONFLICT; }
        if !scene_type(doc,idx,1) { return SCENE_INVALID; }
        let record = ycrdt::child(doc.items[idx]);
        if ycrdt::map_index(doc,record,"tombstone") >= 0 { return MATCH_CONFLICT; }
        let expected = json::member(member,"expectedGroupIds");
        let current = ycrdt::map_index(doc,record,"groupIds");
        if current < 0 || doc.items[current].any_kind == 126 {
            if scene_path_size(expected,false) != 0 { return MATCH_CONFLICT; }
        } else {
            var raw: u8[>..] = [];
            if !ycrdt::any_json(doc,doc.items[current],raw) { return SCENE_INVALID; }
            var nodes: json::Node[>..] = [];
            var buf: u8[>..] = [];
            let path,err = json::parse(raw[..],nodes,buf);
            if err.len > 0 || scene_path_size(path,false) < 0 { return SCENE_INVALID; }
            if !json_equal(path,expected) { return MATCH_CONFLICT; }
        }
        if !json_equal(expected,json::member(member,"nextGroupIds")) { changed = true; }
        targets.push(record);
    }
    if !changed { return ""; }
    var i = 0;
    json::each(members) { member =>
        let next = json::member(member,"nextGroupIds");
        if scene_path_size(next,false) == 0 {
            if !ycrdt::map_delete(doc,targets[i],"groupIds") { return SCENE_INVALID; }
        } else if !ycrdt::map_json(doc,targets[i],"groupIds",next) { return INVALID_MUTATION; }
        i++;
    }
    return "";
}

fn scene_background_value(value: const u8[:]) -> bool {
    if value.len == 0 || value.len > 768 { return false; }
    var length = 0;
    var space = false;
    each_utf8(value) { cp =>
        if cp < 32 || (cp >= 127 && cp <= 159) { return false; }
        space = record_space(cp) && cp != 0xfeff;
        if length == 0 && space { return false; }
        length += if cp >= 0x10000 { 2 } else { 1 };
    }
    return length <= 256 && !space;
}

fn scene_background(doc: ycrdt::YDoc&, parent: ycrdt::Container, input: json::Node?) -> const u8[:] {
    let expected = session_text(input,"expectedBackground");
    let next = session_text(input,"nextBackground");
    let had = session_present(input,"expectedBackground");
    let set = session_present(input,"nextBackground");
    if (had && !scene_background_value(expected)) || (set && !scene_background_value(next)) { return INVALID_MUTATION; }
    let idx = ycrdt::map_index(doc,parent,"background");
    if idx >= 0 && doc.items[idx].any_kind != 119 { return SCENE_INVALID; }
    if had != (idx >= 0) || scene_string(doc,idx) != expected { return MATCH_CONFLICT; }
    if had == set && expected == next { return ""; }
    let ok = if set { ycrdt::map_string(doc,parent,"background",next) } else { ycrdt::map_delete(doc,parent,"background") };
    return if ok { "" } else { SCENE_INVALID };
}
