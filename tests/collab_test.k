import std;
import koffice_policy;
import koffice_collab;

fn test_yjs_v1_wire_codec_state_vector_sync_and_awareness() {
    // Empty StateVector == "AA==" (byte 0x00)
    var sv0 = yjs::StateVector { .. };
    var sv0_b64: u8[>..] = [];
    yjs::sv_to_base64(sv0, sv0_b64);
    assert(sv0_b64[..] == "AA==");

    // Empty UpdateV1 == "AAA=" (bytes 0x00, 0x00)
    var u0: u8[>..] = [];
    var u0_b64: u8[>..] = [];
    yjs::encode_empty_update_v1(u0);
    yjs::b64_encode(u0[..], u0_b64);
    assert(u0_b64[..] == "AAA=");

    // Empty SyncStep1 == "AAABAA==" (bytes 00 00 01 00 — exact match with Rust Yrs & Browser Yjs!)
    var s1: u8[>..] = [];
    var s1_b64: u8[>..] = [];
    yjs::encode_sync_step1(sv0, s1);
    yjs::b64_encode(s1[..], s1_b64);
    assert(s1_b64[..] == "AAABAA==");

    // Non-empty YText UpdateV1 encode -> decode -> advances StateVector clock accurately
    var upd: u8[>..] = [];
    yjs::encode_ytext_insert_v1(42, 0, "content", "Hello Yjs", upd);
    var sv1 = yjs::StateVector { .. };
    var txt: u8[>..] = [];
    assert(yjs::apply_update_v1(upd[..], sv1, txt));
    assert(txt[..] == "Hello Yjs");
    assert(yjs::sv_get(sv1, 42) == 9);

    // YMap set string UpdateV1 encode -> decode
    var mupd: u8[>..] = [];
    yjs::encode_ymap_set_str_v1(7, 0, "office", "title", "Q4 Plan", mupd);
    var sv2 = yjs::StateVector { .. };
    var mtxt: u8[>..] = [];
    assert(yjs::apply_update_v1(mupd[..], sv2, mtxt));
    assert(mtxt[..] == "Q4 Plan");
    assert(yjs::sv_get(sv2, 7) == 1);

    // SyncUpdate & Awareness framing round-trip
    var su: u8[>..] = [];
    yjs::encode_sync_update(upd[..], su);
    let mt, st, off, len, okm = yjs::decode_sync_message(su[..]);
    assert(okm && mt == yjs::MSG_SYNC && st == yjs::SYNC_UPDATE && len == upd.len);

    var aw: u8[>..] = [];
    yjs::encode_awareness(42, 1, "{\"user\":\"Roy\"}", aw);
    let amt, _, _, alen, oka = yjs::decode_sync_message(aw[..]);
    assert(oka && amt == yjs::MSG_AWARENESS && alen > 0);
}

fn test_collab_replica_idempotency_drift_proposals_and_live_lock() {
    var rep = collab::ReplicaStore { .. };
    assert(collab::create_replica(rep, "art-1", "markdown", "u1", "op-init", "edit", 42, ""));
    assert(rep.live && rep.sequence == 1 && rep.sv_b64[..] == "AA==");

    // Typed markdown-replace succeeds with expectedMarkdown=""
    let ok1, r1, _ = collab::apply_typed_mutation(rep, "{\"type\":\"markdown-replace\",\"expectedMarkdown\":\"\",\"markdown\":\"Hello KOffice\"}", "u1", "op-1", "edit", "AA==");
    assert(ok1 && !r1 && rep.content[..] == "Hello KOffice" && rep.sequence == 2);
    assert(rep.caret.anchor_utf16 == 13 && rep.caret.head_utf16 == 13);

    // Idempotent replay of op-1 returns replayed=true WITHOUT advancing sequence!
    let ok_rep, is_rep, _ = collab::apply_typed_mutation(rep, "{\"type\":\"markdown-replace\",\"expectedMarkdown\":\"\",\"markdown\":\"Hello KOffice\"}", "u1", "op-1", "edit", "AA==");
    assert(ok_rep && is_rep && rep.sequence == 2);

    // Optimistic drift guard fails closed when stale ifStateVector="AA==" is sent after mutation!
    let ok_drift, _, err_drift = collab::apply_typed_mutation(rep, "{\"type\":\"markdown-replace-text\",\"find\":\"KOffice\",\"replace\":\"World\"}", "u1", "op-2", "edit", "AA==");
    assert(!ok_drift && err_drift == "office.collaboration.state_vector_drift");

    // Read-only view mode rejected
    let ok_ro, _, err_ro = collab::apply_typed_mutation(rep, "{\"type\":\"markdown-replace-text\",\"find\":\"KOffice\",\"replace\":\"World\"}", "u2", "op-3", "view", "");
    assert(!ok_ro && err_ro == "office.collaboration.permission_denied");

    // Agent proposal in suggest mode + decision
    let ok_p, _, _ = collab::apply_typed_mutation(rep, "{\"type\":\"document-suggestion-create\",\"id\":\"sug-1\",\"text\":\"润色标题\"}", "agent-1", "op-4", "suggest", "");
    assert(ok_p && rep.proposals.len == 1 && rep.proposals[0].status == 0);
    let ok_d, _, _ = collab::apply_typed_mutation(rep, "{\"type\":\"document-suggestion-decide\",\"id\":\"sug-1\",\"decision\":\"accept\"}", "u1", "op-5", "edit", "");
    assert(ok_d && rep.proposals[0].status == 1);

    // Live-replica lock blocks dual office_open via Z3-proved policy
    assert(!policy::session_open_allowed(rep.live, false, false));
}
