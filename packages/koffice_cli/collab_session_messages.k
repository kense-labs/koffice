namespace office_cli;
import std;
import json;
import text.unicode;
import koffice_collab;

fn outbound_message(r: const collab::ReplicaStore&, sender: i64, reason: const u8[:],
                     kind: const u8[:], payload: const u8[:], origin: const u8[:] = "") {
    let record = if kind.len > 0 { "outbound" } else { "outbound-awareness" };
    var msg: u8[>..] = [];
    collab::session_header(r,msg);
    format(msg,",\"senderClientId\":",sender);
    if kind.len > 0 { format(msg,",\"type\":\"",kind,"\""); }
    if origin.len > 0 { format(msg,",\"origin\":",origin); }
    print("{\"schemaVersion\":1,\"type\":\"",record,"\",\"reason\":\"",reason,"\",\"message\":{",msg[..],
          ",\"payloadBase64\":\"",payload,"\"}}");
    flush_stdout();
}

fn outbound_presence(r: const collab::ReplicaStore&, p: const collab::Presence&, reason: const u8[:]) {
    var payload: u8[>..] = [];
    collab::awareness_payload(p,reason == "disconnect",payload);
    outbound_message(r,p.client,reason,"",payload[..]);
}

fn presence_event(p: const collab::Presence&, reason: const u8[:], changed: bool) {
    var snapshot: u8[>..] = [];
    collab::presence_snapshot(p,snapshot);
    print("{\"schemaVersion\":1,\"type\":\"presence\",\"reason\":\"",reason,"\",\"changed\":",changed,",\"snapshot\":",snapshot[..],"}");
    flush_stdout();
}

fn outbound_update(r: const collab::ReplicaStore&, sender: i64, delta: const u8[:],
                   operation: const u8[:], source: collab::SyncOrigin = collab::SyncOrigin { .. }) {
    var origin = source;
    if origin.kind.len == 0 {
        origin.kind.append(if r.actor_kind[..] == "human" { "editor" } else { r.actor_kind[..] });
        origin.actor_id.append(r.actor_id[..]);
        origin.op_id.append(operation);
    }
    var payload: u8[>..] = [];
    var encoded: u8[>..] = [];
    yjs::b64_encode(delta,payload);
    collab::format_origin(encoded,origin);
    outbound_message(r,sender,"durable-update","update",payload[..],encoded[..]);
}

fn poll_session(path: const u8[:], r: collab::ReplicaStore&, sender: i64) -> const u8[:] {
    let sequence = r.sequence;
    let vector = str(r.sv_b64[..]);
    let artifact = r.artifact_id;
    let kind = r.kind;
    let actor = r.actor_id;
    let role = r.actor_kind;
    let ns = r.ns;
    let client = r.client_id;
    let mode = r.mode;
    if !collab::load_store(path,r) { return "office.collaboration.store_not_found"; }
    if r.artifact_id[..] != artifact[..] || r.kind[..] != kind[..] || r.ns[..] != ns[..] || r.mode != mode ||
       r.actor_id[..] != actor[..] || r.actor_kind[..] != role[..] || r.client_id != client {
        return "office.collaboration.document_mismatch";
    }
    if r.sequence < sequence { return "office.collaboration.sequence_ahead"; }
    if r.sequence == sequence {
        if vector[..] != r.sv_b64[..] { return "office.collaboration.invalid_store"; }
        return "";
    }
    let checkpoint = collab::watch_checkpoint(r);
    if sequence >= checkpoint {
        // A stored suffix can contain multiple edits between two polls,
        // including delete-only edits with the same state vector.
        let start = sequence-checkpoint;
        var raw: u8[>..] = [];
        if !yjs::b64_decode(vector[..],raw) || collab::sha256_hex_bytes(raw[..])[..] != r.watch_updates[start].before[..] {
            return "office.collaboration.invalid_store";
        }
        for i in start..r.watch_updates.len {
            let entry = r.watch_updates[i];
            outbound_update(r,sender,collab::watch_delta(r,i),r.receipts[entry.receipt].op_id[..],entry.origin);
        }
        return "";
    }
    // Older stores and the first local bootstrap lack retained bytes.
    // Only one local mutation with a matching receipt can be attributed.
    if r.sequence == sequence+1 && r.events.len > 0 {
        let event = r.events[r.events.len-1];
        let receipt = collab::find_receipt(r,event.op_id[..]);
        if event.sequence == r.sequence && event.summary[..] == "mutated" && event.actor_id[..] == actor[..] &&
           receipt >= 0 && r.receipts[receipt].sequence == r.sequence && r.receipts[receipt].actor_id[..] == actor[..] &&
           r.receipts[receipt].action[..] == event.kind[..] {
            var raw: u8[>..] = [];
            var previous = yjs::StateVector { .. };
            if !yjs::b64_decode(vector[..],raw) || !yjs::sv_decode(raw[..],previous,true) { return "office.collaboration.invalid_store"; }
            var update: u8[>..] = [];
            let error = collab::diff_update(r,previous,update);
            if error.len > 0 { return error; }
            outbound_update(r,sender,update[..],event.op_id[..]);
            return "";
        }
    }
    outbound_message(r,sender,"history-compacted","update",r.last_update_b64[..]);
    outbound_message(r,sender,"history-compacted","sync-step-1",r.sv_b64[..]);
    return "";
}

fn receive_document(path: const u8[:], r: collab::ReplicaStore&, sender: i64, mode: const u8[:],
                    root: json::Node?) -> const u8[:] {
    if !collab::session_members(root,"type message operationId ifStateVectorBase64") { return collab::SESSION_INPUT; }
    let msg = json::member(root,"message");
    var raw: u8[>..] = [];
    var origin = collab::SyncOrigin { .. };
    let peer,err = collab::session_envelope(r,msg,false,raw,origin);
    if err.len > 0 { return err; }
    let kind = collab::session_text(msg,"type");
    let operation = json::member(root,"operationId");
    let op,op_ok = json::as_string(operation);
    if operation != null && !op_ok { return collab::SESSION_INPUT; }
    let expected = json::member(root,"ifStateVectorBase64");
    var expected_b64: u8[>..] = [];
    if expected {
        let encoded,ok = json::as_string(expected);
        if !ok { return collab::SESSION_INPUT; }
        var expected_raw: u8[>..] = [];
        let bad = collab::session_payload(encoded,collab::MAX_VECTOR_BYTES,expected_raw);
        if bad.len > 0 { return bad; }
        var vector = yjs::StateVector { .. };
        let invalid = collab::decode_vector(expected_raw[..],vector);
        if invalid.len > 0 { return invalid; }
        collab::guard_vector(r,expected_raw[..],vector,expected_b64);
    }
    var remote = yjs::StateVector { .. };
    if kind == "sync-step-1" {
        let invalid = collab::decode_vector(raw[..],remote);
        if invalid.len > 0 { return invalid; }
    } else if peer == sender {
        var doc = ycrdt::YDoc { .. };
        var snapshot: u8[>..] = [];
        if !yjs::b64_decode(r.last_update_b64[..],snapshot) || !ycrdt::ydoc_apply_update_v1(doc,snapshot[..],true) {
            return "office.collaboration.invalid_store";
        }
        if !ycrdt::ydoc_apply_update_v1(doc,raw[..],true) { return collab::INVALID_MESSAGE; }
    }
    var op_json: u8[>..] = [];
    if op_ok { json::format_string(op_json,op); } else { op_json.append("null"); }
    let ignored = peer == sender;
    var ack = str("{\"schemaVersion\":1,\"type\":\"received\",\"messageType\":\"",kind,
                  "\",\"operationId\":",op_json[..],",\"ignored\":",ignored);
    if ignored || kind == "sync-step-1" {
        var response: u8[>..] = [];
        if !ignored {
            if op_ok || expected != null { return collab::INVALID_MESSAGE; }
            var update: u8[>..] = [];
            let error = collab::diff_update(r,remote,update);
            if error.len > 0 { return error; }
            yjs::b64_encode(update[..],response);
        }
        print(ack[..],",\"duplicate\":null,\"stateChanged\":null,\"sequence\":null,\"stateVectorBase64\":null}");
        flush_stdout();
        if !ignored { outbound_message(r,sender,"peer-sync-step1","sync-step-2",response[..]); }
        return "";
    }
    if !op_ok { return "office.collaboration.sync_identity_required"; }
    let actor = r.actor_id;
    let payload = collab::session_text(msg,"payloadBase64");
    let ok,replayed,error = collab::apply_binary_update(r,payload,actor[..],op,mode,expected_b64[..],true,null,origin);
    if !ok {
        if error == "office.collaboration.invalid_yjs_update" { return collab::INVALID_MESSAGE; }
        return error;
    }
    if !replayed && !collab::save_store(r,path) { return "office.collaboration.save_failed"; }
    let sequence = r.receipts[collab::find_receipt(r,op)].sequence;
    format(ack,",\"duplicate\":",replayed,",\"stateChanged\":",sequence > 0,",\"sequence\":");
    if sequence == 0 { ack.append("null"); } else { format(ack,sequence); }
    print(ack[..],",\"stateVectorBase64\":\"",r.sv_b64[..],"\"}");
    flush_stdout();
    return "";
}

fn session_record(path: const u8[:], r: collab::ReplicaStore&, p: collab::Presence&, mode: const u8[:],
                  line: const u8[:]) -> bool,const u8[:] {
    if line.len == 0 || !unicode::valid_utf8(line) { return false,collab::SESSION_INPUT; }
    var nodes: json::Node[>..] = []; var buf: u8[>..] = [];
    let root,error = json::parse(line,nodes,buf);
    if error.len != 0 { return false,collab::SESSION_INPUT; }
    let action_name = str(collab::session_text(root,"type"));
    let action = action_name[..];
    if action == "close" || action == "reconnect" || action == "receive" {
        if action != "receive" && !collab::session_members(root,"type") { return false,collab::SESSION_INPUT; }
        let err = poll_session(path,r,p.client);
        if err.len > 0 { return false,err; }
        if action == "close" { return true,""; }
        if action == "receive" { return false,receive_document(path,r,p.client,mode,root); }
        outbound_message(r,p.client,"reconnect","sync-step-1",r.sv_b64[..]);
        if p.clock > 0 {
            if collab::forget_presence(p,0) { presence_event(p,"reconnect-clear",true); }
            outbound_presence(r,p,"reconnect");
        }
        return false,"";
    }
    if action != "set-presence" && action != "receive-awareness" && action != "peer-left" { return false,collab::SESSION_INPUT; }
    if p.clock == 0 { return false,"office.collaboration.presence_unavailable"; }
    if action == "set-presence" {
        if !collab::session_members(root,"type activity location") { return false,collab::SESSION_INPUT; }
        let activity = str(collab::session_text(root,"activity"));
        if !collab::local_presence(p,r.kind[..],activity[..],json::member(root,"location")) {
            return false,collab::INVALID_PRESENCE;
        }
        outbound_presence(r,p,"local-presence");
        presence_event(p,"local-presence",true);
    } else if action == "peer-left" {
        if !collab::session_members(root,"type senderClientId") { return false,collab::SESSION_INPUT; }
        let client = collab::j_i64(json::member(root,"senderClientId"),-1);
        if client < 1 || client > collab::MAX_CLIENT || client == p.client { return false,collab::INVALID_AWARENESS; }
        let changed = collab::forget_presence(p,client);
        presence_event(p,"peer-left",changed);
    } else {
        if !collab::session_members(root,"type message") { return false,collab::SESSION_INPUT; }
        var raw: u8[>..] = [];
        var origin = collab::SyncOrigin { .. };
        let sender,err = collab::session_envelope(r,json::member(root,"message"),true,raw,origin);
        if err.len > 0 { return false,err; }
        let changed,invalid = collab::receive_presence(p,r,sender,raw[..]);
        if invalid.len > 0 { return false,invalid; }
        presence_event(p,"remote-awareness",changed);
    }
    return false,"";
}
