import std;
import json;
import koffice_collab;

fn test_presentation_empty() {
    var doc = ycrdt::YDoc { .. };
    var out: u8[>..] = [];
    assert(collab::project_presentation(doc,"ns",out) == "");
    assert(out[..] == "{\"kind\":\"presentation\",\"containers\":[]}");
    out.clear();
    var total = 0;
    assert(collab::find_presentation(doc,"ns","X",1,out,total) == "" && total == 0);
    assert(collab::change_presentation(doc,"ns",null,out) == collab::INVALID_MUTATION);
}

fn add_scene_type(doc: ycrdt::YDoc&, parent: ycrdt::Container, key: const u8[:], kind: i64) -> ycrdt::Container {
    var item = ycrdt::YItem { client:doc.client_id,clock:ycrdt::ydoc_clock(doc,doc.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,tag:yjs::TAG_TYPE,type_kind:kind,.. };
    ycrdt::set_key(doc,item,key);
    ycrdt::integrate_item(doc,item);
    return ycrdt::child(item);
}

fn scene_fields(doc: ycrdt::YDoc&, parent: ycrdt::Container, src: const u8[:]) {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let obj,err = json::parse(src,nodes,buf);
    assert(err.len == 0);
    guard obj else { assert(false); return; }
    json::each(obj) { field =>
        assert(ycrdt::map_json(doc,parent,field.key,field));
    }
}

fn scene_fixture(doc: ycrdt::YDoc&) -> ycrdt::Container, ycrdt::Container {
    let slide = add_scene_type(doc,ycrdt::named("ns","presentation.slides"),"s",1);
    scene_fields(doc,slide,"{\"id\":\"s\"}");
    let shapes = add_scene_type(doc,slide,"elements",1);
    let order = add_scene_type(doc,slide,"elementOrder",0);
    let record = add_scene_type(doc,shapes,"a",1);
    scene_fields(doc,record,"{\"id\":\"a\",\"type\":\"shape\",\"text\":\"🌟aaaa\",\"x\":3,\"y\":2,\"width\":15,\"height\":50,\"fontSize\":12.5,\"color\":\"blue\",\"fill\":\"green\",\"bold\":false,\"align\":\"left\"}");
    assert(ycrdt::array_push(doc,order,"a"));
    assert(ycrdt::array_push(doc,order,"a"));
    return record,order;
}

fn scene_edit(doc: ycrdt::YDoc&, src: const u8[:], caret: u8[>..]&) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let obj,err = json::parse(src,nodes,buf);
    assert(err.len == 0);
    return collab::change_presentation(doc,"ns",obj,caret);
}

fn test_presentation_positions_and_replacement() {
    var doc = ycrdt::YDoc { .. };
    let record,_ = scene_fixture(doc);
    var out: u8[>..] = [];
    var total = 0;
    assert(collab::find_presentation(doc,"ns","aa",1,out,total) == "" && total == 2);
    assert(find(out[..],"\"indexUtf16\":2") >= 0 && find(out[..],"\"truncated\":true") >= 0);
    out.clear();
    let count = doc.items.len;
    assert(scene_edit(doc,"{\"type\":\"presentation-replace-text\",\"search\":\"aa\",\"replacement\":\"x\",\"expectedMatches\":2,\"occurrence\":1,\"indexUtf16\":1}",out) == collab::MATCH_CONFLICT);
    assert(doc.items.len == count && doc.deletes.len == 0);
    assert(scene_edit(doc,"{\"type\":\"presentation-replace-text\",\"search\":\"aa\",\"replacement\":\"x\",\"expectedMatches\":2}",out) == "");
    assert(out.len == 0 && doc.items.len == count+1);
    assert(collab::project_presentation(doc,"ns",out) == "");
    assert(find(out[..],"🌟xx") >= 0 && find(out[..],"12.5") >= 0);
    scene_fields(doc,record,"{\"tombstone\":true}");
    out.clear();
    assert(collab::project_presentation(doc,"ns",out) == collab::SCENE_INVALID);
}

fn test_presentation_find_ceiling() {
    var doc = ycrdt::YDoc { .. };
    let record,order = scene_fixture(doc);
    var src = str("{\"text\":\"");
    for _ in 4097 { src.push('x'); }
    src.append("\"}");
    scene_fields(doc,record,src[..]);
    var total = 0;
    var out: u8[>..] = [];
    assert(collab::find_presentation(doc,"ns","x",2,out,total) == "" && total == 4096);
    assert(scene_edit(doc,"{\"type\":\"presentation-replace-text\",\"search\":\"x\",\"replacement\":\"\",\"expectedMatches\":4096}",out) == collab::MUTATION_TOO_LARGE);
    assert(ycrdt::array_push(doc,order,"missing"));
    assert(collab::find_presentation(doc,"ns","x",1,out,total) == collab::SCENE_INVALID);
}

fn test_presentation_splice_creates_and_reuses_fragment() {
    var doc = ycrdt::YDoc { .. };
    let record,_ = scene_fixture(doc);
    var out: u8[>..] = [];
    let split = "{\"type\":\"presentation-splice\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"elementId\":\"a\",\"indexUtf16\":1,\"deleteUtf16\":0,\"expectedSlice\":\"\",\"insert\":\"x\"}";
    assert(scene_edit(doc,split,out) == collab::RANGE_INVALID);
    assert(ycrdt::map_index(doc,record,"textFragment") == -1);
    let insert = "{\"type\":\"presentation-splice\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"elementId\":\"a\",\"indexUtf16\":2,\"deleteUtf16\":0,\"expectedSlice\":\"\",\"insert\":\"x\"}";
    assert(scene_edit(doc,insert,out) == "");
    assert(find(out[..],"\"indexUtf16\":3") >= 0);
    let index = ycrdt::map_index(doc,record,"textFragment");
    assert(index >= 0);
    let fragment = ycrdt::child(doc.items[index]);
    assert(scene_edit(doc,insert,out) == "");
    assert(ycrdt::text_read(doc,fragment,out) && out[..] == "🌟xxaaaa");
    assert(scene_edit(doc,"{\"type\":\"presentation-replace-text\",\"search\":\"aa\",\"replacement\":\"甲\",\"expectedMatches\":2}",out) == "");
    assert(ycrdt::text_read(doc,fragment,out) && out[..] == "🌟xx甲甲");
    var empty = yjs::StateVector { .. };
    var wire: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,empty,wire));
    var reopened = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(reopened,wire[..],true));
    assert(ycrdt::text_read(reopened,fragment,out) && out[..] == "🌟xx甲甲");
}

fn test_presentation_object_order_and_tombstone() {
    var doc = ycrdt::YDoc { .. };
    let _,order = scene_fixture(doc);
    var out: u8[>..] = [];
    let element = "{\"id\":\"b\",\"type\":\"shape\",\"text\":\"box\",\"x\":1,\"y\":0,\"width\":12.5,\"height\":16,\"fontSize\":12,\"color\":\"blue\",\"fill\":\"white\",\"bold\":false,\"align\":\"center\"}";
    let create = str("{\"type\":\"presentation-create-element\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"element\":",element,"}");
    let erase = str("{\"type\":\"presentation-delete-element\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"expectedElement\":",element,"}");
    assert(scene_edit(doc,create[..],out) == "");
    assert(scene_edit(doc,"{\"type\":\"presentation-move-element\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"elementId\":\"a\",\"afterElementId\":\"b\"}",out) == "");
    assert(collab::project_presentation(doc,"ns",out) == "");
    assert(find(out[..],"box") < find(out[..],"🌟aaaa"));
    var count = 0;
    for item in doc.items {
        if !item.deleted && ycrdt::belongs(item,order) { count++; }
    }
    assert(count == 2);
    assert(scene_edit(doc,erase[..],out) == "");
    assert(scene_edit(doc,erase[..],out) == "");
    assert(scene_edit(doc,create[..],out) == collab::MATCH_CONFLICT);
}

fn test_presentation_group_failure_preserves_siblings() {
    var doc = ycrdt::YDoc { .. };
    let record,_ = scene_fixture(doc);
    var out: u8[>..] = [];
    let good = "{\"elementId\":\"a\",\"expectedGroupIds\":[],\"nextGroupIds\":[\"g\"]}";
    let gone = "{\"elementId\":\"gone\",\"expectedGroupIds\":[],\"nextGroupIds\":[\"g\"]}";
    let group = str("{\"type\":\"presentation-set-group\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"members\":[",good,",",gone,"]}");
    assert(scene_edit(doc,group[..],out) == collab::MATCH_CONFLICT);
    assert(ycrdt::map_index(doc,record,"groupIds") < 0);
    assert(scene_edit(doc,"{\"type\":\"presentation-set-background\",\"containerKind\":\"slide\",\"containerId\":\"s\",\"nextBackground\":\"#001122\"}",out) == "");
    assert(scene_edit(doc,"{\"type\":\"presentation-set-background\",\"containerKind\":\"slide\",\"containerId\":\"s\"}",out) == collab::MATCH_CONFLICT);
}
