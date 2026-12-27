namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .yjs_v1;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_presentation;
import .replica_presentation_objects;

struct SceneEdit {
    parent: ycrdt::Container,
    fragment: ycrdt::Container,
    first: i64,
    after: i64,
    begin: i64,
    end: i64,
}

fn scene_replace(doc: ycrdt::YDoc&, scene: const Scene&, first: i64, end: i64,
                 search: const u8[:], replacement: const u8[:]) -> const u8[:] {
    // Integrating a Yjs item can move every subsequent array index.
    // Resolve every target to its immutable client/clock before writing.
    var edits: SceneEdit[>..] = [];
    var bytes: u8[>..] = [];
    var i = first;
    while i < end {
        let group = i;
        let hit = scene.hits[i];
        let source = scene.text[hit.begin..hit.end];
        var text: u8[>..] = [];
        var offset = 0;
        while i < end && scene.hits[i].element == hit.element {
            let at = scene.hits[i].pos;
            if text.len+at-offset+replacement.len > SCENE_BYTES { return INVALID_MUTATION; }
            text.append(source[offset..at]);
            text.append(replacement);
            offset = at+search.len;
            i++;
        }
        text.append(source[offset..]);
        if text[..] == source { continue; }
        var fragment = ycrdt::Container { .. };
        if hit.fragment >= 0 { fragment = ycrdt::child(doc.items[hit.fragment]); }
        let begin = bytes.len;
        json::format_string(bytes,text[..]);
        if bytes.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
        if bytes.len-begin > SCENE_BYTES { return INVALID_MUTATION; }
        edits.push(SceneEdit { parent:ycrdt::child(doc.items[hit.element]),fragment:fragment,first:group,after:i,begin:begin,end:bytes.len });
    }
    for edit in edits {
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let val,err = json::parse(bytes[edit.begin..edit.end],nodes,buf);
        if err.len > 0 || !ycrdt::map_json(doc,edit.parent,"text",val) { return INVALID_MUTATION; }
        if edit.fragment.client >= 0 {
            // Right-to-left edits preserve every earlier UTF-16 position.
            let width = grapheme::utf16_len(search);
            var j = edit.after;
            while j > edit.first {
                j--;
                if !ycrdt::text_splice(doc,edit.fragment,scene.hits[j].utf16,width,replacement) {
                    return SCENE_INVALID;
                }
            }
        }
    }
    return "";
}

// Separate decoding errors (invalid MCP parameters) from semantic conflicts.
fn presentation_parameters(mutation: json::Node?) -> bool {
    let action = session_text(mutation,"type");
    let kind = session_text(mutation,"containerKind");
    if session_present(mutation,"containerKind") && kind != "slide" && kind != "master" && kind != "layout" { return false; }
    if presentation_object(action) { return scene_object_parameters(mutation,action); }
    if action == "presentation-splice" {
        let keys = "type containerKind containerId elementId indexUtf16 deleteUtf16 expectedSlice insert";
        if !session_members(mutation,keys) || kind.len == 0 { return false; }
        for key in split("containerId elementId expectedSlice insert",' ') {
            let _,ok = json::as_string(json::member(mutation,key));
            if !ok { return false; }
        }
        for key in split("indexUtf16 deleteUtf16",' ') {
            let value = j_i64(json::member(mutation,key),-1);
            if value < 0 || value > 4294967295 { return false; }
        }
        return true;
    }
    let allowed = "type search replacement expectedMatches occurrence containerKind containerId elementId indexUtf16";
    if !session_members(mutation,allowed) || action != "presentation-replace-text" {
        return false;
    }
    for key in split("search replacement containerId elementId",' ') {
        if key == "search" || key == "replacement" || session_present(mutation,key) {
            let _,ok = json::as_string(json::member(mutation,key));
            if !ok { return false; }
        }
    }
    for key in split("expectedMatches occurrence indexUtf16",' ') {
        if key == "expectedMatches" || session_present(mutation,key) {
            let value = j_i64(json::member(mutation,key),-1);
            if value < 0 || value > 4294967295 { return false; }
        }
    }
    return true;
}

fn change_presentation(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?, caret: u8[>..]&) -> const u8[:] {
    if !presentation_parameters(mutation) { return INVALID_MUTATION; }
    let action = session_text(mutation,"type");
    let result = if presentation_object(action) { scene_object_change(doc,ns,mutation) }
                 else if action == "presentation-splice" { scene_splice(doc,ns,mutation) }
                 else { scene_replace_text(doc,ns,mutation) };
    if result.len > 0 { return result; }
    // Escaping, style and geometry all count toward the element limit.
    // Validate the temporary document before the store publishes it.
    var projection: u8[>..] = [];
    let issue = project_presentation(doc,ns,projection);
    if issue.len > 0 { return if issue == SCENE_INVALID { INVALID_MUTATION } else { issue }; }
    presentation_cursor(mutation,caret);
    return "";
}

fn scene_replace_text(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?) -> const u8[:] {
    let search = session_text(mutation,"search");
    let replacement,_ = json::as_string(json::member(mutation,"replacement"));
    let expected = j_i64(json::member(mutation,"expectedMatches"),-1);
    let occurrence = if session_present(mutation,"occurrence") { j_i64(json::member(mutation,"occurrence"),-1) } else { 0 };
    let index = if session_present(mutation,"indexUtf16") { j_i64(json::member(mutation,"indexUtf16"),-2) } else { -1 };
    let kind = session_text(mutation,"containerKind");
    let container = session_text(mutation,"containerId");
    let element = session_text(mutation,"elementId");
    if search.len == 0 || expected < 1 || expected > MAX_MATCHES || occurrence > expected ||
       (occurrence == 0 && session_present(mutation,"occurrence")) ||
       (session_present(mutation,"containerId") && container.len == 0) || (session_present(mutation,"elementId") && element.len == 0) ||
       (occurrence == 0 && expected != 1 && (kind.len > 0 || container.len > 0 || element.len > 0 || index >= 0)) {
        return INVALID_MUTATION;
    }
    var scene = Scene { .. };
    let issue = scene_walk(doc,ns,search,scene);
    if issue.len > 0 { return issue; }
    if scene.hits.len > MAX_MATCHES { return MUTATION_TOO_LARGE; }
    if scene.hits.len != expected { return MATCH_CONFLICT; }
    let first = max(0,occurrence-1);
    let hit = scene.hits[first];
    if (kind.len > 0 && scene_kind(hit.kind) != kind) ||
       (container.len > 0 && scene_key(doc,hit.container) != container) ||
       (element.len > 0 && scene_key(doc,hit.element) != element) ||
       (index >= 0 && hit.utf16 != index) { return MATCH_CONFLICT; }
    let end = if occurrence == 0 { expected } else { occurrence };
    return scene_replace(doc,scene,first,end,search,replacement);
}

fn presentation_cursor(mutation: json::Node?, out: u8[>..]&) {
    let action = session_text(mutation,"type");
    if presentation_object(action) && action != "presentation-update-element" { return; }
    let kind = session_text(mutation,"containerKind");
    let container = session_text(mutation,"containerId");
    let element = session_text(mutation,"elementId");
    if kind.len == 0 || container.len == 0 || element.len == 0 { return; }
    out.append("{\"kind\":\"presentation\",\"containerKind\":");
    json::format_string(out,kind);
    out.append(",\"containerId\":");
    json::format_string(out,container);
    out.append(",\"elementId\":");
    json::format_string(out,element);
    if session_text(mutation,"type") == "presentation-splice" {
        let start = j_i64(json::member(mutation,"indexUtf16"),0);
        format(out,",\"indexUtf16\":",start+grapheme::utf16_len(session_text(mutation,"insert")));
    }
    out.push('}');
}

fn scene_splice(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?) -> const u8[:] {
    let container = session_text(mutation,"containerId");
    let element = session_text(mutation,"elementId");
    let index = j_i64(json::member(mutation,"indexUtf16"),0);
    let count = j_i64(json::member(mutation,"deleteUtf16"),0);
    let expected = session_text(mutation,"expectedSlice");
    let insert = session_text(mutation,"insert");
    if !record_identifier(container,256) || !record_identifier(element,256) || grapheme::utf16_len(expected) != count {
        return INVALID_MUTATION;
    }
    let key = str("presentation.",session_text(mutation,"containerKind"),"s");
    let page = ycrdt::map_index(doc,ycrdt::named(ns,key[..]),container);
    if page < 0 { return MATCH_CONFLICT; }
    let shapes = ycrdt::map_index(doc,ycrdt::child(doc.items[page]),"elements");
    if !scene_type(doc,shapes,1) { return SCENE_INVALID; }
    let idx = ycrdt::map_index(doc,ycrdt::child(doc.items[shapes]),element);
    if idx < 0 { return MATCH_CONFLICT; }
    var scene = Scene { target:idx,.. };
    let issue = scene_walk(doc,ns,"",scene);
    if issue.len > 0 { return issue; }
    if scene.hits.len == 0 { return MATCH_CONFLICT; }
    if index+count > 4294967295 || index+grapheme::utf16_len(insert) > 4294967295 { return MUTATION_TOO_LARGE; }
    let begin = grapheme::utf16_to_byte_offset(scene.text[..],index);
    let end = grapheme::utf16_to_byte_offset(scene.text[..],index+count);
    if begin < 0 || end < 0 { return RANGE_INVALID; }
    if scene.text[begin..end] != expected { return MATCH_CONFLICT; }
    if scene.text.len-expected.len+insert.len > SCENE_BYTES { return INVALID_MUTATION; }

    // First splice promotes the string to shared text. Existing peers keep
    // the same parent and the original map payload remains a fallback.
    if scene.hits[0].fragment >= 0 {
        let existing = ycrdt::child(doc.items[scene.hits[0].fragment]);
        return if ycrdt::text_splice(doc,existing,index,count,insert) { "" } else { SCENE_INVALID };
    }
    let parent = ycrdt::child(doc.items[idx]);
    let fragment,ok = ycrdt::map_type(doc,parent,"textFragment",2);
    if !ok { return SCENE_INVALID; }
    if !ycrdt::text_splice(doc,fragment,0,0,scene.text[..]) { return SCENE_INVALID; }
    if !ycrdt::text_splice(doc,fragment,index,count,insert) { return SCENE_INVALID; }
    return "";
}

fn presentation_object(action: const u8[:]) -> bool {
    return action == "presentation-create-element" || action == "presentation-update-element" ||
           action == "presentation-delete-element" || action == "presentation-move-element" ||
           action == "presentation-move-slide" || action == "presentation-set-group" ||
           action == "presentation-set-background";
}
