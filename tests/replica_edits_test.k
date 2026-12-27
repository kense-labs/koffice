import std;
import koffice_collab;

fn seeded(r: collab::ReplicaStore&, client: i64 = 54) {
    assert(collab::create_replica(r,"doc","markdown","writer","join","edit",client,""));
    let ok,_,_ = collab::apply_typed_mutation(r,
        """{"type":"markdown-replace","expectedMarkdown":"","markdown":"😀甲乙甲😀甲"}""","writer","first","edit","");
    assert(ok);
}

fn test_replica_splice_round_trip_and_retry() {
    var seed = collab::ReplicaStore { .. };
    seeded(seed);
    var peer = collab::ReplicaStore { .. };
    assert(collab::create_replica(peer,"doc","markdown","other","join","edit",77,seed.last_update_b64[..]));
    let edit = """{"type":"markdown-splice","indexUtf16":2,"deleteUtf16":1,"expectedSlice":"甲","insert":"🦀"}""";
    let ok,prior,_ = collab::apply_typed_mutation(peer,edit,"other","edit","edit",seed.sv_b64[..]);
    assert(ok && !prior && peer.content[..] == "😀🦀乙甲😀甲" && peer.caret.head_utf16 == 4);
    let again,replay,_ = collab::apply_typed_mutation(peer,edit,"other","edit","edit",seed.sv_b64[..]);
    assert(again && replay && peer.sequence == 2);
    let merged,_,_ = collab::apply_binary_update(seed,peer.last_update_b64[..],"writer","receive","edit","",true);
    assert(merged && seed.content[..] == peer.content[..]);
}

fn test_replica_replace_all_then_occurrence() {
    var r = collab::ReplicaStore { .. };
    seeded(r);
    let edit = """{"type":"markdown-replace-text","search":"甲","replacement":"😀","expectedMatches":3}""";
    let ok,_,_ = collab::apply_typed_mutation(r,edit,"writer","all","edit","");
    assert(ok && r.content[..] == "😀😀乙😀😀😀");
    let remove = """{"type":"markdown-replace-text","search":"😀","replacement":"","expectedMatches":5,"occurrence":3,"indexUtf16":5}""";
    let removed,_,_ = collab::apply_typed_mutation(r,remove,"writer","remove","edit","");
    assert(removed && r.content[..] == "😀😀乙😀😀" && r.caret.head_utf16 == 5);
    var copy = collab::ReplicaStore { .. };
    assert(collab::create_replica(copy,"doc","markdown","viewer","join","view",22,r.last_update_b64[..]));
    assert(copy.content[..] == r.content[..]);
}

fn test_invalid_edits_do_not_consume_receipts_or_change_clocks() {
    var r = collab::ReplicaStore { .. };
    seeded(r);
    let before = str(r.last_update_b64[..]);
    let vector = str(r.sv_b64[..]);
    let bad = """{"type":"markdown-splice","indexUtf16":1,"deleteUtf16":0,"expectedSlice":"","insert":"x"}""";
    let a,_,ea = collab::apply_typed_mutation(r,bad,"writer","same","edit","");
    let b,_,eb = collab::apply_typed_mutation(r,
        """{"type":"markdown-replace-text","search":"甲","replacement":"x","expectedMatches":2}""","writer","same","edit","");
    let c,_,ec = collab::apply_typed_mutation(r,
        """{"type":"markdown-replace","expectedMarkdown":"😀甲乙甲😀甲"}""","writer","same","edit","");
    let d,_,ed = collab::apply_typed_mutation(r,
        """{"type":"unsupported","text":"surprise"}""","writer","same","edit","");
    assert(!a && !b && !c && !d && ea == collab::RANGE_INVALID && eb == collab::MATCH_CONFLICT);
    assert(ec == collab::INVALID_MUTATION && ed == ec && r.sv_b64[..] == vector[..]);
    assert(r.last_update_b64[..] == before[..] && r.content[..] == "😀甲乙甲😀甲" && r.receipts.len == 2);
}

fn test_replica_vector_reloads_up_to_decoder_limit() {
    var r = collab::ReplicaStore { .. };
    var sv = yjs::StateVector { .. };
    for i in yjs::MAX_VECTOR_CLIENTS {
        sv.entries.push(yjs::ClockEntry { client_id: yjs::MAX_CLIENT_ID-i, clock: i+1 });
    }
    assert(collab::store_vector(r,sv) && r.sv_b64.len > 256);
    var raw: u8[>..] = [];
    assert(collab::decode_vector_base64(r.sv_b64[..],raw).len == 0);
    var reloaded = yjs::StateVector { .. };
    assert(collab::decode_vector(raw[..],reloaded).len == 0 && reloaded.entries.len == sv.entries.len);
    sv.entries.push(yjs::ClockEntry { client_id: 1, clock: 1 });
    let before = str(r.sv_b64[..]);
    assert(!collab::store_vector(r,sv) && r.sv_b64[..] == before[..]);
}

fn test_deletion_keeps_yjs_predecessors_on_both_cut_edges() {
    var r = collab::ReplicaStore { .. };
    seeded(r);
    let edit = """{"type":"markdown-splice","indexUtf16":2,"deleteUtf16":5,"expectedSlice":"甲乙甲😀","insert":""}""";
    let ok,_,_ = collab::apply_typed_mutation(r,edit,"writer","cut","edit","");
    assert(ok && r.content[..] == "😀甲");
    var update: u8[>..] = [];
    assert(yjs::b64_decode(r.last_update_b64[..],update));
    var doc = ycrdt::YDoc { .. };
    assert(ycrdt::ydoc_apply_update_v1(doc,update[..],true));
    var pieces = 0;
    for item in doc.items {
        if item.parent_name[..] != "aster.office.markdown.source" { continue; }
        if pieces > 0 {
            assert(item.has_origin && item.origin_client == item.client && item.origin_clock == item.clock-1);
        }
        pieces++;
    }
    assert(pieces == 3);
}
