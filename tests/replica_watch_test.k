import std;
import json;
import koffice_collab;

fn start_watch(r: collab::ReplicaStore&) {
    assert(collab::create_replica(r,"doc","markdown","writer","create","edit",7,""));
    let ok,_,_ = collab::apply_typed_mutation(r,
        """{"type":"markdown-replace","expectedMarkdown":"","markdown":"甲🌟"}""","writer","seed","edit","");
    assert(ok && r.sequence == 2 && collab::watch_checkpoint(r) == 2);
}

fn test_watch_replays_original_deltas_and_delete_only_changes() {
    var r = collab::ReplicaStore { .. };
    start_watch(r);
    var peer = collab::ReplicaStore { .. };
    assert(collab::create_replica(peer,"doc","markdown","reader","join","edit",8,r.last_update_b64[..]));
    let insert = """{"type":"markdown-splice","indexUtf16":1,"deleteUtf16":0,"expectedSlice":"","insert":"乙"}""";
    let ok,_,_ = collab::apply_typed_mutation(r,insert,"writer","insert","edit","");
    assert(ok && r.watch_updates.len == 1 && collab::watch_checkpoint(r) == 2);
    let cut = """{"type":"markdown-splice","indexUtf16":2,"deleteUtf16":2,"expectedSlice":"🌟","insert":""}""";
    let deleted,_,_ = collab::apply_typed_mutation(r,cut,"writer","cut","edit","");
    assert(deleted && r.content[..] == "甲乙" && r.sequence == 4 && r.watch_updates.len == 2);
    let first = r.watch_updates[0];
    let second = r.watch_updates[1];
    assert(first.before[..] != first.after[..] && first.after[..] == second.before[..]);
    assert(second.before[..] == second.after[..] && second.after[..] == collab::watch_vector_hash(r)[..]);
    for entry,i in r.watch_updates {
        let delta = collab::watch_delta(r,i);
        let rec = r.receipts[entry.receipt];
        assert(rec.sequence == i+3 && rec.update_hash[..] == collab::sha256_hex_bytes(delta)[..]);
        var encoded: u8[>..] = [];
        yjs::b64_encode(delta,encoded);
        let applied,_,_ = collab::apply_binary_update(peer,encoded[..],"reader",rec.op_id[..],"edit","",true);
        assert(applied && peer.watch_updates.len == i+1 && collab::watch_delta(peer,i) == delta);
        assert(collab::watch_vector_hash(peer)[..] == entry.after[..]);
    }
    assert(peer.content[..] == r.content[..]);
}

fn test_watch_retry_checkpoint_and_new_replica_boundary() {
    var r = collab::ReplicaStore { .. };
    start_watch(r);
    let edit = """{"type":"markdown-replace","expectedMarkdown":"甲🌟","markdown":"乙"}""";
    let ok,_,_ = collab::apply_typed_mutation(r,edit,"writer","edit","edit","");
    let again,replay,_ = collab::apply_typed_mutation(r,edit,"writer","edit","edit","");
    assert(ok && again && replay && r.watch_updates.len == 1 && r.sequence == 3);
    let saved,_,_ = collab::checkpoint(r,"writer","cp","edit",false,"");
    assert(saved && collab::watch_checkpoint(r) == 4 && r.watch_bytes.len == 0);
    let next,_,_ = collab::apply_typed_mutation(r,
        """{"type":"markdown-replace","expectedMarkdown":"乙","markdown":"丙"}""","writer","later","edit","");
    assert(next && collab::watch_checkpoint(r) == 4 && r.watch_updates.len == 1 && r.sequence == 5);
    let duplicate,prior,_ = collab::checkpoint(r,"writer","cp","edit",false,"");
    assert(duplicate && prior && r.watch_updates.len == 1 && r.sequence == 5);
    assert(collab::create_replica(r,"second","markdown","writer","start","edit",13,""));
    assert(r.watch_updates.len == 0 && r.watch_bytes.len == 0 && collab::watch_checkpoint(r) == 1);
}

fn test_watch_history_does_not_publish_updates_for_a_different_actor() {
    var local = collab::ReplicaStore { .. };
    start_watch(local);
    var other = collab::ReplicaStore { .. };
    assert(collab::create_replica(other,"doc","markdown","other","join","edit",8,local.last_update_b64[..]));
    let ok,_,_ = collab::apply_typed_mutation(other,
        """{"type":"markdown-replace","expectedMarkdown":"甲🌟","markdown":"他"}""","other","edit","edit","");
    assert(ok);
    let applied,_,_ = collab::apply_binary_update(local,other.last_update_b64[..],"other","incoming","edit","",true);
    assert(applied && local.content[..] == "他" && collab::watch_checkpoint(local) == local.sequence);
    assert(local.watch_updates.len == 0 && local.watch_bytes.len == 0);
}

fn test_watch_history_compacts_at_capacity_without_losing_the_current_edit() {
    var r = collab::ReplicaStore { .. };
    start_watch(r);
    let edit = """{"type":"markdown-splice","indexUtf16":0,"deleteUtf16":0,"expectedSlice":"","insert":"x"}""";
    for i in collab::WATCH_UPDATE_LIMIT+1 {
        let op = str("append-",i);
        let ok,_,_ = collab::apply_typed_mutation(r,edit,"writer",op[..],"edit","");
        assert(ok && r.watch_updates.len > 0 && r.watch_updates.len <= collab::WATCH_UPDATE_LIMIT);
        assert(r.watch_bytes.len <= collab::WATCH_BYTE_LIMIT);
        let entry = r.watch_updates[r.watch_updates.len-1];
        assert(r.receipts[entry.receipt].op_id[..] == op[..]);
        assert(r.receipts[entry.receipt].sequence == r.sequence);
    }
    assert(collab::watch_checkpoint(r) > 2 && r.sequence == collab::WATCH_UPDATE_LIMIT+3);
}

fn test_multi_client_delete_set_preserves_clock_order_within_each_client() {
    var doc = ycrdt::YDoc { .. };
    ycrdt::record_delete(doc,9,6,4);
    ycrdt::record_delete(doc,7,3,2);
    ycrdt::record_delete(doc,9,1,3);
    ycrdt::record_delete(doc,7,0,2);
    var vector = yjs::StateVector { .. };
    var raw: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,vector,raw));
    let expected: u8[14] = [0,2,7,2,0,2,3,2,9,2,1,3,6,4];
    assert(raw[..] == expected[..]);
}
