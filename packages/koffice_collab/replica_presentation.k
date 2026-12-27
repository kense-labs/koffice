// The scene order is shared by projection, find and guarded replacement.
// Map keys are local to a slide/master/layout, never global element IDs.
namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .yjs_v1;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_presentation_change;
import .replica_presentation_json;
import .replica_presentation_claims;

const SCENE_INVALID: const u8[:] = "office.collaboration.content_invalid";
const SCENE_BYTES: i64 = 8388608;

struct SceneHit {
    kind: i64 = 0,
    container: i64 = 0,
    element: i64 = 0,
    fragment: i64 = -1,
    begin: i64 = 0,
    end: i64 = 0,
    pos: i64 = 0,
    utf16: i64 = 0,
}

root struct Scene {
    work: i64 = MAX_MESSAGE,
    target: i64 = -1,
    hits: SceneHit[>..] = [],
    text: u8[>..] = [],
    projection: u8[>..] = [],
}

fn scene_kind(kind: i64) -> const u8[:] {
    return if kind == 0 { "slide" } else if kind == 1 { "master" } else { "layout" };
}

fn scene_key(doc: const ycrdt::YDoc&, i: i64) -> const u8[:] {
    return ycrdt::map_key(doc,doc.items[i]);
}

fn scene_string(doc: const ycrdt::YDoc&, i: i64) -> const u8[:] {
    if i < 0 { return ""; }
    let it = doc.items[i];
    if it.tag != yjs::TAG_ANY || it.any_kind != 119 { return ""; }
    return doc.val_pool[it.val_off..it.val_off+it.val_len];
}

fn scene_type(doc: const ycrdt::YDoc&, i: i64, kind: i64) -> bool {
    return i >= 0 && doc.items[i].tag == yjs::TAG_TYPE && doc.items[i].type_kind == kind;
}

// Duplicate positions converge to the first occurrence. A container may be
// absent from an old order array, whereas every active element must occur.
fn scene_order(doc: const ycrdt::YDoc&, parent: ycrdt::Container, order: ycrdt::Container,
               elements: bool, list: i64[>..]&, work: i64&) -> bool {
    var records: i64[>..] = [];
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,parent) { continue; }
        if !it.has_sub || !scene_type(doc,i,1) || !record_identifier(scene_key(doc,i),256) { return false; }
        records.push(i);
    }
    work -= doc.items.len*(records.len+2);
    if work < 0 { return false; }
    sort(records[..]) { a,b => compare(scene_key(doc,a),scene_key(doc,b)) < 0 }
    var used: bool[>..] = [];
    used.resize(records.len,false);
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,order) { continue; }
        let id = scene_string(doc,i);
        var lo = 0;
        var hi = records.len;
        while lo < hi {
            let mid = (lo+hi)/2;
            if compare(scene_key(doc,records[mid]),id) < 0 { lo = mid+1; }
            else { hi = mid; }
        }
        if lo == records.len || scene_key(doc,records[lo]) != id {
            if elements { return false; }
        } else if !used[lo] {
            used[lo] = true;
            list.push(records[lo]);
        }
    }
    for idx,i in records {
        if i > 0 && scene_key(doc,records[i-1]) == scene_key(doc,idx) { return false; }
        if elements {
            let tomb = ycrdt::map_index(doc,ycrdt::child(doc.items[idx]),"tombstone");
            if tomb >= 0 && doc.items[tomb].any_kind != 120 { return false; }
            if (tomb >= 0) == used[i] { return false; }
        } else if !used[i] { list.push(idx); }
    }
    return true;
}

fn scene_valid(node: json::Node?, id: const u8[:]) -> bool {
    if session_text(node,"id") != id { return false; }
    let kind = session_text(node,"type");
    if kind != "shape" && kind != "text" && kind != "image" && kind != "chart" &&
       kind != "line" && kind != "table" { return false; }
    for key in split("x y width height fontSize",' ') {
        let _,ok = json::as_f64(json::member(node,key));
        if !ok { return false; }
    }
    for key in split("text color fill",' ') {
        let _,ok = json::as_string(json::member(node,key));
        if !ok { return false; }
    }
    let _,flag = json::as_bool(json::member(node,"bold"));
    let align = session_text(node,"align");
    return flag && (align == "left" || align == "center" || align == "right");
}

fn scene_record(doc: const ycrdt::YDoc&, element: i64, out: u8[>..]&, fragment: i64&) -> bool {
    let parent = ycrdt::child(doc.items[element]);
    fragment = ycrdt::map_index(doc,parent,"textFragment");
    out.push('{');
    for it in doc.items {
        if it.deleted || !ycrdt::belongs(it,parent) { continue; }
        if !it.has_sub { return false; }
        let key = ycrdt::map_key(doc,it);
        if key == "tombstone" { continue; }
        if fragment >= 0 && (key == "text" || key == "textFragment") { continue; }
        if out.len > 1 { out.push(','); }
        json::format_string(out,key);
        out.push(':');
        if !ycrdt::any_json(doc,it,out) { return false; }
    }
    if fragment >= 0 {
        if !scene_type(doc,fragment,2) { return false; }
        let text = ycrdt::child(doc.items[fragment]);
        var value: u8[>..] = [];
        if !ycrdt::text_read(doc,text,value) { return false; }
        out.append(",\"text\":");
        json::format_string(out,value[..]);
    }
    out.push('}');
    return out.len <= SCENE_BYTES;
}

fn scene_element(doc: const ycrdt::YDoc&, kind: i64, container: i64, element: i64,
                 needle: const u8[:], scene: Scene&) -> bool {
    var record: u8[>..] = [];
    var fragment = -1;
    if !scene_record(doc,element,record,fragment) { return false; }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let node,err = json::parse(record[..],nodes,buf);
    let id = scene_key(doc,element);
    if err.len > 0 || !scene_valid(node,id) { return false; }
    let text = session_text(node,"text");
    if scene.target >= 0 {
        if element == scene.target {
            scene.text.append(text);
            scene.hits.push(SceneHit { element:element,fragment:fragment,.. });
        }
        return true;
    }
    if needle.len == 0 {
        scene.projection.append("{\"elementId\":");
        json::format_string(scene.projection,id);
        format(scene.projection,",\"element\":",record[..],"}");
        return true;
    }
    if scene.hits.len > MAX_MATCHES { return true; }
    var positions: MatchPosition[>..] = [];
    text_positions(text,needle,MAX_MATCHES+1-scene.hits.len,positions);
    let begin = scene.text.len;
    if positions.len > 0 { scene.text.append(text); }
    for hit in positions {
        scene.hits.push(SceneHit { kind:kind,container:container,element:element,fragment:fragment,
            begin:begin,end:scene.text.len,pos:hit.offset,utf16:hit.index_utf16 });
    }
    return true;
}

fn scene_walk(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], scene: Scene&) -> const u8[:] {
    if !scene_claims(doc,ns,scene.work) { return if scene.work < 0 { MUTATION_TOO_LARGE } else { SCENE_INVALID }; }
    let project = needle.len == 0 && scene.target < 0;
    for kind in 3 {
        let name = scene_kind(kind);
        let maps = str("presentation.",name,"s");
        let order = str("presentation.",name,"-order");
        var containers: i64[>..] = [];
        if !scene_order(doc,ycrdt::named(ns,maps[..]),ycrdt::named(ns,order[..]),false,containers,scene.work) {
            return if scene.work < 0 { MUTATION_TOO_LARGE } else { SCENE_INVALID };
        }
        for idx in containers {
            let parent = ycrdt::child(doc.items[idx]);
            let id = scene_key(doc,idx);
            if scene_string(doc,ycrdt::map_index(doc,parent,"id")) != id { return SCENE_INVALID; }
            let elements = ycrdt::map_index(doc,parent,"elements");
            let positions = ycrdt::map_index(doc,parent,"elementOrder");
            if !scene_type(doc,elements,1) || !scene_type(doc,positions,0) { return SCENE_INVALID; }
            var ordered: i64[>..] = [];
            if !scene_order(doc,ycrdt::child(doc.items[elements]),ycrdt::child(doc.items[positions]),true,ordered,scene.work) {
                return if scene.work < 0 { MUTATION_TOO_LARGE } else { SCENE_INVALID };
            }
            if project {
                if scene.projection.len > 0 { scene.projection.push(','); }
                format(scene.projection,"{\"containerKind\":\"",name,"\",\"containerId\":");
                json::format_string(scene.projection,id);
                scene.projection.append(",\"elements\":[");
            }
            for element,i in ordered {
                if i > 0 && project { scene.projection.push(','); }
                if !scene_element(doc,kind,idx,element,needle,scene) { return SCENE_INVALID; }
                if scene.projection.len > MAX_MESSAGE || scene.text.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
            }
            if project { scene.projection.append("]}"); }
        }
    }
    return "";
}

fn project_presentation(doc: const ycrdt::YDoc&, ns: const u8[:], out: u8[>..]&) -> const u8[:] {
    var scene = Scene { .. };
    let issue = scene_walk(doc,ns,"",scene);
    if issue.len > 0 { return issue; }
    format(out,"{\"kind\":\"presentation\",\"containers\":[",scene.projection[..],"]}");
    return "";
}

fn scene_anchor(doc: const ycrdt::YDoc&, hit: SceneHit, out: u8[>..]&) {
    format(out,",\"containerKind\":\"",scene_kind(hit.kind),"\",\"containerId\":");
    json::format_string(out,scene_key(doc,hit.container));
    out.append(",\"elementId\":");
    json::format_string(out,scene_key(doc,hit.element));
}

fn find_presentation(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], limit: i64,
                     out: u8[>..]&, total: i64&) -> const u8[:] {
    if needle.len == 0 { return INVALID_MUTATION; }
    if limit <= 0 { return "office.collaboration.find_limit_invalid"; }
    var scene = Scene { .. };
    let issue = scene_walk(doc,ns,needle,scene);
    if issue.len > 0 { return issue; }
    total = min(MAX_MATCHES,scene.hits.len);
    out.append("{\"search\":");
    json::format_string(out,needle);
    format(out,",\"matchCount\":",total,",\"truncated\":",scene.hits.len > min(total,limit),",\"matches\":[");
    for hit,i in scene.hits {
        if i >= min(total,limit) { break; }
        if i > 0 { out.push(','); }
        format(out,"{\"occurrence\":",i+1,",\"text\":");
        json::format_string(out,needle);
        scene_anchor(doc,hit,out);
        format(out,",\"indexUtf16\":",hit.utf16,"}");
        if out.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    }
    out.append("]}");
    return "";
}
