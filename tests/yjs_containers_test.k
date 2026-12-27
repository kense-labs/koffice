import std;
import koffice_collab;

fn test_gc_spans_survive_forwarding_and_partial_vectors() {
    // Yrs checkpointed three characters belonging to a removed child.
    var wire: u8[7] = [1,1,44,0,0,3,0];
    var d = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(d,wire[..],true));
    assert(ycrdt::ydoc_apply_update_v1(d,wire[..],true));
    assert(ycrdt::ydoc_clock(d,44) == 3);
    var remote = yjs::StateVector { .. };
    var out: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(d,remote,out));
    assert(out[..] == wire[..]);
    yjs::sv_set(remote,44,2);
    assert(ycrdt::ydoc_encode_update_v1(d,remote,out));
    let tail: u8[7] = [1,1,44,2,0,1,0];
    assert(out[..] == tail[..]);
    wire[5] = 0;
    assert(!ycrdt::ydoc_apply_update_v1(d,wire[..],true));
}

fn test_container_identity_survives_long_keys_and_nested_edits() {
    var doc = ycrdt::YDoc { client_id:77,.. };
    let root = ycrdt::named("aster.office","spreadsheet.sheets");
    let key = "销售部 2026 年 12 月 第 1 批次 核对用 采购明细表，包含中文和 emoji 🌏";
    let left,l = ycrdt::map_type(doc,root,key,1);
    let right,r = ycrdt::map_type(doc,root,"other",1);
    assert(l && r);
    let text1,ok1 = ycrdt::map_type(doc,left,"0:0",2);
    let text2,ok2 = ycrdt::map_type(doc,right,"0:0",2);
    assert(ok1 && ok2);
    assert(ycrdt::text_splice(doc,text1,0,0,"a🌏b"));
    assert(ycrdt::text_splice(doc,text2,0,0,"other"));
    assert(!ycrdt::text_splice(doc,text1,2,0,"split"));
    assert(ycrdt::text_splice(doc,text1,1,2,"中文"));
    var sv = yjs::StateVector { .. };
    var data: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,data));
    var peer = ycrdt::YDoc { client_id:13,.. };
    assert(ycrdt::ydoc_apply_update_v1(peer,data[..],true));
    assert(ycrdt::map_index(peer,root,key) >= 0);
    var text: u8[>..] = [];
    assert(ycrdt::text_read(peer,text1,text) && text[..] == "a中文b");
    assert(ycrdt::text_read(peer,text2,text) && text[..] == "other");
    assert(ycrdt::map_delete(peer,left,"0:0"));
    assert(ycrdt::map_index(peer,left,"0:0") < 0);
    assert(ycrdt::text_read(peer,text1,text) && text.len == 0);
    assert(ycrdt::text_read(peer,text2,text) && text[..] == "other");
}

fn test_any_map_integers_and_negative_zero_roundtrip() {
    var d = ycrdt::YDoc { client_id:43,.. };
    ycrdt::ydoc_map_set(d,"pdf.source","byteLength",125,"",4096);
    var wire: u8[13] = [1,1,12,0,40,1,0,1,107,1,125,64,0];
    assert(ycrdt::ydoc_apply_update_v1(d,wire[..],true));
    var empty = yjs::StateVector { .. };
    var snapshot: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(d,empty,snapshot));
    var loaded = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(loaded,snapshot[..],true));
    let i = ycrdt::map_index(loaded,ycrdt::named("pdf","source"),"byteLength");
    assert(i >= 0 && loaded.items[i].int_val == 4096);
    let j = ycrdt::item_index(loaded,12,0);
    var value: u8[>..] = [];
    assert(j >= 0 && ycrdt::any_json(loaded,loaded.items[j],value));
    assert(value[..] == "-0.0");
    var state = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(loaded,state);
    assert(state.entries.len == 2 && state.entries[0].client_id == 12 && state.entries[1].client_id == 43);
}

fn test_duplicate_delete_updates_do_not_grow_the_next_checkpoint() {
    var doc = ycrdt::YDoc { client_id:42,.. };
    ycrdt::ydoc_text_insert(doc,"plain","abc🌏xyz");
    ycrdt::ydoc_text_splice(doc,"plain",3,2,"");
    var remote = yjs::StateVector { .. };
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,remote,first));
    for _ in 5 { assert(ycrdt::ydoc_apply_update_v1(doc,first[..],true)); }
    assert(ycrdt::ydoc_encode_update_v1(doc,remote,second));
    assert(second[..] == first[..]);
    ycrdt::apply_delete_span(doc,42,5,2);
    ycrdt::apply_delete_span(doc,42,1,3);
    assert(doc.deletes.len == 1);
    assert(doc.deletes[0].clock == 1 && doc.deletes[0].len == 6);
    var visible: u8[>..] = [];
    ycrdt::ydoc_read_text(doc,"plain",visible);
    assert(visible[..] == "az");
}

fn test_merged_snapshot_extends_known_prefix_including_astral_text() {
    var doc = ycrdt::YDoc { client_id:42,.. };
    var peer = ycrdt::YDoc { client_id:42,.. };
    ycrdt::ydoc_text_insert(doc,"plain","abc🌏");
    ycrdt::ydoc_text_insert(peer,"plain","abc🌏中文");
    var remote = yjs::StateVector { .. };
    var full: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(peer,remote,full));
    assert(ycrdt::ydoc_apply_update_v1(doc,full[..],true));
    var visible: u8[>..] = [];
    ycrdt::ydoc_read_text(doc,"plain",visible);
    assert(visible[..] == "abc🌏中文");
    assert(ycrdt::ydoc_clock(doc,42) == 7);
}

fn test_partial_delete_before_text_survives_reload() {
    var peer = ycrdt::YDoc { client_id:42,.. };
    ycrdt::ydoc_text_insert(peer,"plain","ab🌏cd");
    var remote = yjs::StateVector { .. };
    var full: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(peer,remote,full));
    var doc = ycrdt::YDoc { .. };
    var tombstones: u8[8] = [0,1,42,2,1,1,4,1];
    assert(ycrdt::ydoc_apply_update_v1(doc,tombstones[..],true));
    assert(ycrdt::ydoc_apply_update_v1(doc,full[..],true));
    var text: u8[>..] = [];
    ycrdt::ydoc_read_text(doc,"plain",text);
    assert(text[..] == "a🌏d");
    assert(ycrdt::ydoc_encode_update_v1(doc,remote,full));
    var saved = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(saved,full[..],true));
    ycrdt::ydoc_read_text(saved,"plain",text);
    assert(text[..] == "a🌏d");
}

fn test_packed_yarray_reopens_and_forwards_the_unseen_suffix() {
    // A single ContentAny struct has 1,025 distinct element clocks.
    var packed: u8[>..] = [];
    for b in [1,1,44,0,8,1,1,97] { packed.push(b as! u8); }
    yjs::write_var_uint(packed,1025);
    for n in 1025 { assert(yjs::write_any_int(n,packed)); }
    packed.push(0);
    var doc = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(doc,packed[..],true));
    assert(ycrdt::ydoc_clock(doc,44) == 1025);
    assert(doc.items[1024].int_val == 1024);
    var sv = yjs::StateVector { .. };
    var data: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,data));
    assert(data[..] == packed[..]);
    var peer = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(peer,data[..],true));
    assert(peer.items.len == 1025 && peer.items[1023].int_val == 1023);
    yjs::sv_set(sv,44,1024);
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,data));
    assert(data.len < 20);
    assert(ycrdt::ydoc_apply_update_v1(peer,data[..],true));
    assert(peer.items.len == 1025 && peer.items[1024].int_val == 1024);
}

fn test_expanded_array_must_fit_the_next_update() {
    var packed: u8[>..] = [];
    for b in [1,2,44,0,8,1,1,97] { packed.push(b as! u8); }
    // This client declared a second struct, so the first can occupy at
    // most MAX_CLIENT_STRUCTS-1 clocks after expansion.
    yjs::write_var_uint(packed,yjs::MAX_CLIENT_STRUCTS);
    for _ in yjs::MAX_CLIENT_STRUCTS { packed.push(126); }
    for b in [8,1,1,98,1,126,0] { packed.push(b as! u8); }
    var doc = ycrdt::YDoc { .. };
    assert(!ycrdt::ydoc_apply_update_v1(doc,packed[..],true));
    assert(doc.items.len == 0);
}

fn test_concurrent_map_entries_remove_the_losing_subtree_in_both_orders() {
    let fields = ycrdt::named("record","values");
    var left = ycrdt::YDoc { client_id:65,.. };
    var right = ycrdt::YDoc { client_id:151,.. };
    let first,ok1 = ycrdt::map_type(left,fields,"value",2);
    let second,ok2 = ycrdt::map_type(right,fields,"value",2);
    assert(ok1 && ok2);
    assert(ycrdt::text_splice(left,first,0,0,"left"));
    assert(ycrdt::text_splice(right,second,0,0,"right"));
    var sv = yjs::StateVector { .. };
    var lhs: u8[>..] = [];
    var rhs: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(left,sv,lhs));
    assert(ycrdt::ydoc_encode_update_v1(right,sv,rhs));
    assert(ycrdt::ydoc_apply_update_v1(left,rhs[..],true));
    assert(ycrdt::ydoc_apply_update_v1(right,lhs[..],true));
    assert(ycrdt::deleted_clocks(left) == 5 && ycrdt::deleted_clocks(right) == 5);
    assert(ycrdt::ydoc_encode_update_v1(left,sv,lhs));
    assert(ycrdt::ydoc_encode_update_v1(right,sv,rhs));
    assert(lhs[..] == rhs[..] && find(lhs[..],"left") < 0);
    var merged = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(merged,lhs[..],true));
    let selected = ycrdt::map_index(merged,fields,"value");
    assert(selected >= 0 && merged.items[selected].client == 151);
    var text: u8[>..] = [];
    assert(ycrdt::text_read(merged,second,text) && text[..] == "right");
}

fn test_concurrent_initializer_cannot_hide_a_foreign_artifact() {
    var main = ycrdt::YDoc { client_id:151,.. };
    var other = ycrdt::YDoc { client_id:65,.. };
    ycrdt::bootstrap_canonical(main,"team","current","markdown","");
    ycrdt::bootstrap_canonical(other,"team","other","markdown","");
    var sv = yjs::StateVector { .. };
    var wire: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(other,sv,wire));
    assert(ycrdt::ydoc_apply_update_v1(main,wire[..],true));
    assert(collab::replica_identity(main,"team","current","markdown") == "office.collaboration.artifact_mismatch");
}

fn test_text_replacements_follow_removed_utf16_clocks() {
    var doc = ycrdt::YDoc { client_id:88,.. };
    ycrdt::ydoc_text_insert(doc,"source","A🌏BC");
    doc.client_id = 90;
    ycrdt::ydoc_text_splice(doc,"source",3,1,"");
    ycrdt::ydoc_text_splice(doc,"source",1,2,"新");
    var value: u8[>..] = [];
    ycrdt::ydoc_read_text(doc,"source",value);
    assert(value[..] == "A新C");
    var found = false;
    for item in doc.items {
        if item.client != 90 { continue; }
        assert(item.has_origin && item.origin_client == 88 && item.origin_clock == 3);
        assert(item.has_right && item.right_client == 88 && item.right_clock == 4);
        found = true;
    }
    assert(found);
}

fn test_merged_text_and_deletions_keep_the_unknown_suffix() {
    var doc = ycrdt::YDoc { client_id:11,.. };
    ycrdt::ydoc_text_insert(doc,"root","A🌏");
    ycrdt::ydoc_text_splice(doc,"root",3,0,"后");
    ycrdt::ydoc_text_splice(doc,"root",4,0,"!");
    var sv = yjs::StateVector { .. };
    var wire: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,wire));
    assert(wire[1] == 1 && find(wire[..],"A🌏后!") >= 0);
    yjs::sv_set(sv,11,1);
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,wire));
    assert(wire[1] == 1 && wire[3] == 1 && find(wire[..],"🌏后!") >= 0);
    ycrdt::ydoc_text_splice(doc,"root",3,2,"");
    ycrdt::ydoc_text_splice(doc,"root",0,3,"");
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,wire));
    assert(wire[1] == 1 && wire[3] == 1 && wire[7] == 4);
    assert(find(wire[..],"🌏") < 0 && find(wire[..],"后") < 0);
}
