namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_presentation;

// Read the visible predecessor once per distinct record. The insertion
// position counts raw order entries, excluding every occurrence being moved.
struct ScenePosition {
    predecessor: i64 = -1,
    present: bool = false,
    destination: i64 = -1,
}

fn scene_position(doc: const ycrdt::YDoc&, records: ycrdt::Container, order: ycrdt::Container,
                  id: const u8[:], after: const u8[:], position: ScenePosition&) -> const u8[:] {
    var seen: bool[>..] = [];
    seen.resize(doc.items.len,false);
    var work = MAX_MESSAGE;
    var index = 0;
    var previous = -1;
    if after.len == 0 { position.destination = 0; }
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,order) { continue; }
        let key = scene_string(doc,i);
        if it.has_sub || !record_identifier(key,256) { return SCENE_INVALID; }
        work -= doc.items.len;
        if work < 0 { return MUTATION_TOO_LARGE; }
        if key != id { index++; }
        let entry = ycrdt::map_index(doc,records,key);
        if !scene_type(doc,entry,1) || seen[entry] { continue; }
        seen[entry] = true;
        let tomb = ycrdt::map_index(doc,ycrdt::child(doc.items[entry]),"tombstone");
        if tomb >= 0 && doc.items[tomb].any_kind == 120 { continue; }
        if key == id {
            position.predecessor = previous;
            position.present = true;
        }
        if key == after { position.destination = index; }
        previous = i;
    }
    if position.destination < 0 { return MATCH_CONFLICT; }
    return "";
}

fn scene_move(doc: ycrdt::YDoc&, records: ycrdt::Container, order: ycrdt::Container, mutation: json::Node?,
              slide: bool) -> const u8[:] {
    let id = session_text(mutation,if slide { "slideId" } else { "elementId" });
    let before_key = if slide { "expectedAfterSlideId" } else { "expectedAfterElementId" };
    let after_key = if slide { "afterSlideId" } else { "afterElementId" };
    let before = session_text(mutation,before_key);
    let after = session_text(mutation,after_key);
    if !record_identifier(id,256) || before == id || after == id ||
       (session_present(mutation,before_key) && !record_identifier(before,256)) ||
       (session_present(mutation,after_key) && !record_identifier(after,256)) { return INVALID_MUTATION; }
    var position = ScenePosition { .. };
    let issue = scene_position(doc,records,order,id,after,position);
    if issue.len > 0 { return issue; }
    if !position.present { return MATCH_CONFLICT; }
    let same = scene_string(doc,position.predecessor) == after;
    // Aster checks the expected predecessor first only for slides.
    if (slide || !same) && scene_string(doc,position.predecessor) != before { return MATCH_CONFLICT; }
    if same { return ""; }
    if !ycrdt::array_remove_string(doc,order,id) || !ycrdt::array_insert(doc,order,position.destination,id) {
        return SCENE_INVALID;
    }
    var next = ScenePosition { .. };
    let result = scene_position(doc,records,order,id,after,next);
    if result.len > 0 || !next.present || scene_string(doc,next.predecessor) != after { return SCENE_INVALID; }
    return "";
}
