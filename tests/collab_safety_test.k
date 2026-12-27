import std;
import os;
import koffice_collab;

const CHANGE: const u8[:] = "{\"type\":\"markdown-replace\",\"expectedMarkdown\":\"\",\"markdown\":\"协作\"}";

fn test_replica_permissions_are_bounded_by_the_persisted_mode() {
    var r = collab::ReplicaStore { .. };
    assert(collab::parse_mode("owner") == -1 && collab::parse_mode("") == -1);
    assert(!collab::create_replica(r,"a","markdown","alice","init","unknown",1,""));
    assert(collab::create_replica(r,"a","markdown","alice","init","comment",1,""));
    let a, _, ea = collab::apply_typed_mutation(r,CHANGE,"alice","a","edit","");
    let b, _, eb = collab::apply_binary_update(r,"AAA=","alice","b","edit","");
    let c, _, ec = collab::checkpoint(r,"alice","c","edit",true,"");
    assert(!a && !b && !c && ea == "office.collaboration.permission_denied" && ea == eb && eb == ec);
    let injected, _, _ = collab::apply_typed_mutation(r,
        "{\"type\":\"document-comment-write\",\"text\":\"unauthorized\"}","alice","d","comment","");
    assert(!injected && r.sequence == 1 && r.content.len == 0 && r.live);
    let comment = "{\"type\":\"document-comment-create\",\"text\":\"审阅\"}";
    let ok, _, _ = collab::apply_typed_mutation(r,comment,"alice","e","comment","");
    let spoof, replay, err = collab::apply_typed_mutation(r,comment,"alice","e","unknown","");
    assert(ok && !spoof && !replay && err == "office.collaboration.invalid_mode");
    assert(r.sequence == 2 && r.proposals.len == 1 && r.content.len == 0);
}

fn test_replica_receipts_bind_actor_action_payload_and_recheck_authorization() {
    var dir: u8[>..] = [];
    assert(os::create_temp_dir("koffice-collab-receipt-",dir));
    defer os::remove_dir_all(dir[..]);
    let path = str(dir[..],"/store.json");
    var source = collab::ReplicaStore { .. };
    assert(collab::create_replica(source,"a","markdown","alice","init","edit",1,""));
    let ok, replay, _ = collab::apply_typed_mutation(source,CHANGE,"alice","id","edit","AA==");
    assert(ok && !replay && collab::save_store(source,path[..]));
    var r = collab::ReplicaStore { .. };
    assert(collab::load_store(path[..],r));
    let retry, duplicate, _ = collab::apply_typed_mutation(r,CHANGE,"alice","id","edit","AA==");
    assert(retry && duplicate && r.sequence == 2 && r.content[..] == "协作");
    let a, _, ea = collab::apply_typed_mutation(r,CHANGE,"bob","id","edit","");
    let b, _, eb = collab::apply_typed_mutation(r,"{\"type\":\"markdown.replace_all\",\"text\":\"other\"}","alice","id","edit","");
    let c, _, ec = collab::apply_binary_update(r,"AAA=","alice","id","edit","");
    let d, _, ed = collab::checkpoint(r,"alice","id","edit",true,"");
    assert(!a && !b && !c && !d && ea == "office.collaboration.operation_id_conflict" && ea == eb && eb == ec && ec == ed);
    let denied, replayed, err = collab::apply_typed_mutation(r,CHANGE,"alice","id","view","");
    assert(!denied && !replayed && err == "office.collaboration.permission_denied");
    assert(r.live && r.sequence == 2 && r.events.len == 2 && r.receipts.len == 2);
    let saved, _, _ = collab::checkpoint(r,"alice","check","edit",false,"");
    let leave, _, _ = collab::checkpoint(r,"alice","check","edit",true,"");
    assert(saved && !leave && r.live && r.sequence == 3);
}

fn test_replica_rejected_input_preserves_existing_state() {
    var dir: u8[>..] = [];
    assert(os::create_temp_dir("koffice-collab-reject-",dir));
    defer os::remove_dir_all(dir[..]);
    let path = str(dir[..],"/bad.json");
    var r = collab::ReplicaStore { .. };
    assert(collab::create_replica(r,"a","markdown","alice","init","edit",1,""));
    let ok, _, _ = collab::apply_typed_mutation(r,CHANGE,"alice","id","edit","");
    assert(ok && !collab::create_replica(r,"other","markdown","bob","init","view",2,"!"));
    assert(write_file_atomic(path[..],"{\"artifactId\":\"other\",\"actorId\":\"bob\",\"kind\":\"markdown\",\"mode\":\"typo\"}"));
    assert(!collab::load_store(path[..],r));
    let invalid, _, _ = collab::apply_binary_update(r,"!","alice","op","edit","");
    let too_long, _, _ = collab::apply_typed_mutation(r,CHANGE,"alice",
        "01234567890123456789012345678901234567890123456789012345678901234","edit","");
    assert(!invalid && !too_long && r.artifact_id[..] == "a" && r.mode == collab::MODE_EDIT);
    assert(r.sequence == 2 && r.content[..] == "协作" && r.receipts.len == 2);
    assert(!collab::save_store(r,dir[..]));
}

fn test_replica_legacy_receipt_is_readable_but_not_proof_of_replay() {
    var dir: u8[>..] = [];
    assert(os::create_temp_dir("koffice-collab-legacy-",dir));
    defer os::remove_dir_all(dir[..]);
    let path = str(dir[..],"/legacy.json");
    let raw = """{"artifactId":"x","actorId":"alice","kind":"markdown","mode":"edit","sequence":1,"receipts":[{"operationId":"old","action":"applied","sequence":1}]}""";
    assert(write_file_atomic(path[..],raw));
    var r = collab::ReplicaStore { .. };
    assert(collab::load_store(path[..],r));
    let ok, replay, err = collab::apply_binary_update(r,"AAA=","alice","old","edit","");
    assert(!ok && !replay && err == "office.collaboration.operation_id_conflict");
    let fresh, _, _ = collab::apply_binary_update(r,"AAA=","alice","new","edit","");
    assert(fresh && r.sequence == 2 && collab::save_store(r,path[..]) && collab::load_store(path[..],r));
    let retry, seen, _ = collab::apply_binary_update(r,"AAA=","alice","new","edit","");
    assert(retry && seen && r.sequence == 2);
}

fn test_unencodable_checkpoint_cannot_advance_an_operation() {
    // Each incoming DeleteSet fits the limit independently, their union does not.
    var seed: u8[>..] = [];
    seed.push(0);
    yjs::write_var_uint(seed,yjs::MAX_VECTOR_CLIENTS);
    for i in yjs::MAX_VECTOR_CLIENTS {
        yjs::write_var_uint(seed,yjs::MAX_VECTOR_CLIENTS-i);
        seed.push(1); seed.push(0); seed.push(1);
    }
    var replica = collab::ReplicaStore { .. };
    assert(collab::initialize_replica(replica,"a","markdown","alice","init","edit",9000,seed[..],true) == "");
    let original = str(replica.last_update_b64[..]);
    let sv = str(replica.sv_b64[..]);
    var peer = ycrdt::YDoc { client_id:9001,.. };
    ycrdt::ydoc_text_insert(peer,"aster.office.markdown.source","content");
    ycrdt::apply_delete_span(peer,9001,0,1);
    var empty = yjs::StateVector { .. };
    var raw: u8[>..] = [];
    var update: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(peer,empty,raw));
    yjs::b64_encode(raw[..],update);
    let ok,retry,issue = collab::apply_binary_update(replica,update[..],"alice","write","edit","",true);
    assert(!ok && !retry && issue == "office.collaboration.input_too_large");
    assert(replica.sv_b64[..] == sv[..] && replica.last_update_b64[..] == original[..]);
    assert(replica.sequence == 1 && replica.content.len == 0 && replica.receipts.len == 1);
}
