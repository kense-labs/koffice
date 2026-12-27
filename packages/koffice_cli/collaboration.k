namespace office_cli;
import .collab_watch;
import .collab_watch_schema;
import .collab_find;
import .collab_receipt;
import .collab_session;
import .collab_wire;

fn read_replica_input(path: const u8[:], raw: u8[>..]&, limit: i64 = collab::MAX_MESSAGE) -> const u8[:] {
    let meta, found = os::lstat(path);
    if !found { return "office.collaboration.input_unavailable"; }
    if meta.kind != 1 { return "office.collaboration.input_invalid"; }
    if meta.size > limit { return "office.collaboration.input_too_large"; }
    let id = os_reader::open(path);
    if id == 0 { return "office.collaboration.input_failed"; }
    defer os_reader::close(id);
    var chunk: u8[>..] = [];
    loop {
        chunk.clear();
        let count = os_reader::read(id, chunk, min(65536, limit + 1 - raw.len));
        if count < 0 { return "office.collaboration.input_failed"; }
        if count == 0 { break; }
        raw.append(chunk[..]);
        if raw.len > limit { return "office.collaboration.input_too_large"; }
    }
    return "";
}

fn replica_input_code(issue: const u8[:]) -> const u8[:] {
    if issue == "office.collaboration.document_mismatch" { return "office.collaboration.kind_mismatch"; }
    if issue == "office.collaboration.invalid_yjs_update" { return "office.collaboration.update_invalid"; }
    return issue;
}

fn read_collab_vector(argv: const u8[:][:], diff: bool, raw: u8[>..]&, vector: yjs::StateVector&) -> const u8[:] {
    let encoded = if diff { "--state-vector" } else { "--if-state-vector" };
    let path = if diff { "--state-vector-input" } else { "--if-state-vector-input" };
    if has_flag(argv, encoded) {
        if has_flag(argv, path) { return "office.collaboration.usage"; }
        let err = collab::decode_vector_base64(flag_val(argv, encoded), raw);
        if err.len > 0 { return err; }
    } else if has_flag(argv, path) {
        let err = read_replica_input(flag_val(argv,path),raw,collab::MAX_VECTOR_BYTES);
        if err.len > 0 { return err; }
    } else { return ""; }
    return collab::decode_vector(raw[..], vector);
}

fn cmd_collab(pos: const u8[:][:], argv: const u8[:][:], out_path: const u8[:], as_json: bool) -> i64 {
    if pos.len < 2 {
        return emit_err(as_json, "use.office.usage", "collab requires subcommand: create|join|inspect|read|find|diff|sync-step1|encode-update|handle-message|session|apply|mutate|watch|checkpoint|leave");
    }
    let sub = pos[1];

    if sub == "encode-update" {
        let in_p = flag_val(argv, "--input");
        if in_p.len == 0 { return emit_err(as_json, "use.office.usage", "encode-update requires --input <update.bin>"); }
        var upd_raw: u8[>..] = [];
        let issue = read_replica_input(in_p,upd_raw);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot read update input"); }
        var msg: u8[>..] = [];
        yjs::encode_sync_update(upd_raw[..], msg);
        let output_issue = write_sync_output(out_path,msg[..]);
        if output_issue.len > 0 { return emit_err(as_json,output_issue,"Cannot write sync message"); }
        var response = str("{\"action\":\"encode-update\"");
        sync_output_fields(response,"message",out_path,msg[..]);
        response.push('}');
        emit_ok(as_json,"Encoded Yjs v1 sync update message.",response[..]);
        return 0;
    }

    if pos.len < 3 {
        return emit_err(as_json, "use.office.usage", str("collab ", sub, " requires <store>"));
    }
    let store_path = pos[2];
    let requested = if has_flag(argv,"--mode") { flag_val(argv,"--mode") } else { "edit" };
    if collab::parse_mode(requested) < 0 {
        return emit_err(as_json,"office.collaboration.invalid_mode","Unknown collaboration mode");
    }

    if sub == "create" || sub == "join" {
        let art = flag_val(argv, "--artifact-id");
        let knd = flag_val(argv, "--kind");
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        var cid = 0;
        if has_flag(argv,"--client-id") {
            let n,ok = parse_int(flag_val(argv,"--client-id"));
            if !ok || n < 0 { return emit_err(as_json,"office.collaboration.usage","Expected a positive client number"); }
            if n == 0 || n > yjs::MAX_CLIENT_ID {
                return emit_err(as_json,"office.collaboration.client_id_invalid","Expected a non-zero 53-bit client number");
            }
            cid = n;
        }
        var raw_in: u8[>..] = [];
        if sub == "join" {
            let issue = read_replica_input(flag_val(argv,"--input"),raw_in);
            if issue.len > 0 { return emit_err(as_json,issue,"Cannot read initial update"); }
        }
        var rep = collab::ReplicaStore { .. };
        let ns = if has_flag(argv,"--namespace") { flag_val(argv,"--namespace") } else { ycrdt::DEFAULT_NS };
        let actor_kind = if has_flag(argv,"--actor-kind") { flag_val(argv,"--actor-kind") } else { "agent" };
        let identity_err = collab::configure_replica(rep, ns, actor_kind);
        if identity_err.len > 0 { return emit_err(as_json, identity_err, "Invalid replica namespace or actor kind"); }
        let created = collab::open_replica_store(rep,store_path,art,knd,act,op,requested,cid,raw_in[..],sub == "join");
        if created.len > 0 {
            return emit_err(as_json,replica_input_code(created),"Cannot initialize the collaboration replica");
        }
        var insp: u8[>..] = [];
        collab::inspect_json(rep, store_path, insp);
        let action = if sub == "join" { "joined" } else { "created" };
        emit_ok(as_json, str("Collaboration replica ", action, "."), str("{\"action\":\"", action, "\",\"replica\":", insp[..], "}"));
        return 0;
    }

    var rep = collab::ReplicaStore { .. };
    if !collab::load_store(store_path, rep) {
        return emit_err(as_json, "office.collaboration.store_not_found", str("Cannot load replica store: ", store_path));
    }
    let receiving = sub == "handle-message" || sub == "apply" || sub == "checkpoint" || sub == "leave";
    let named = has_flag(argv,"--artifact-id") || has_flag(argv,"--kind") || has_flag(argv,"--mode");
    let identity = named || has_flag(argv,"--actor-id") || has_flag(argv,"--operation-id") ||
                   has_flag(argv,"--if-state-vector") || has_flag(argv,"--if-state-vector-input");
    if receiving && (sub != "handle-message" || identity) {
        // Keep the original actor + operation shortcut on local stores.
        // A caller specifying document scope must provide the whole tuple.
        if !has_flag(argv,"--actor-id") || !has_flag(argv,"--operation-id") ||
           (named && (!has_flag(argv,"--artifact-id") || !has_flag(argv,"--kind") || !has_flag(argv,"--mode"))) {
            return emit_err(as_json,"office.collaboration.usage","Supply actor and operation IDs plus the complete mode, artifact and kind when scoped");
        }
    }
    let stored_artifact = rep.artifact_id;
    let stored_kind = rep.kind;
    var scope = collab::SyncScope {
        artifact: if named { flag_val(argv,"--artifact-id") } else { stored_artifact[..] },
        kind: if named { flag_val(argv,"--kind") } else { stored_kind[..] },
        markdown_import: sub == "apply",
    };
    if !receiving && ((has_flag(argv,"--artifact-id") && flag_val(argv,"--artifact-id") != rep.artifact_id[..]) ||
       (has_flag(argv,"--kind") && flag_val(argv,"--kind") != rep.kind[..])) {
        return emit_err(as_json,"office.collaboration.document_mismatch","Wrong collaboration document");
    }
    if (sub == "serve" || sub == "sync-ws") && (rep.mode != collab::MODE_EDIT || requested != "edit") {
        return emit_err(as_json,"office.collaboration.permission_denied","Two-way synchronization requires edit access");
    }

    if sub == "inspect" {
        var insp: u8[>..] = [];
        collab::inspect_json(rep, store_path, insp);
        emit_ok(as_json, insp[..], inspection_reply(insp[..]));
        return 0;
    }
    if sub == "session" && session_streaming(argv) {
        return run_session(store_path,rep,requested,argv,as_json);
    }
    if sub == "read" || sub == "session" {
        let projection = has_flag(argv,"--projection");
        var data: u8[>..] = [];
        let issue = replica_read_json(rep,sub,projection,false,data);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot project this replica. Check the initialized Office roots."); }
        emit_ok(as_json,if projection { data[..] } else { rep.content[..] },data[..]);
        return 0;
    }
    if sub == "find" {
        let explicit_limit = has_flag(argv,"--limit");
        let n,ok = parse_int(flag_val(argv,"--limit"));
        let limit = if !explicit_limit { collab::FIND_DEFAULT } else if ok { n } else { 0 };
        var out: u8[>..] = []; var human: u8[>..] = [];
        let err = replica_find_result(rep,flag_val(argv,"--find"),limit,explicit_limit,false,out,human);
        if err.len > 0 { return emit_err(as_json,err,"Expected non-empty search text and a limit from 1 through 200"); }
        emit_ok(as_json,human[..],out[..]);
        return 0;
    }
    var vector = yjs::StateVector { .. };
    var raw_vector: u8[>..] = [];
    let vector_err = read_collab_vector(argv, sub == "diff", raw_vector, vector);
    if vector_err.len > 0 {
        return emit_err(as_json, vector_err, "Supply one Yjs v1 state vector as standard Base64 or a binary file");
    }
    if sub == "diff" {
        var update: u8[>..] = [];
        let err = collab::diff_update(rep, vector, update);
        if err.len > 0 { return emit_err(as_json, err, "Cannot compute Yjs v1 diff"); }
        let output_issue = write_sync_output(out_path,update[..]);
        if output_issue.len > 0 { return emit_err(as_json,output_issue,"Cannot write diff output"); }
        var dj: u8[>..] = [];
        collab::diff_json(rep, update[..], dj, out_path);
        emit_ok(as_json, dj[..], dj[..]);
        return 0;
    }
    var vector_b64: u8[>..] = [];
    if raw_vector.len > 0 { collab::guard_vector(rep, raw_vector[..], vector, vector_b64); }
    let if_sv = vector_b64[..];
    if sub == "sync-step1" {
        if out_path.len == 0 {
            var inline: u8[>..] = [];
            collab::sync_step1_json(rep,inline);
            emit_ok(as_json,inline[..],inline[..]);
            return 0;
        }
        var sv = yjs::StateVector { .. };
        var sv_raw: u8[>..] = [];
        if yjs::b64_decode(rep.sv_b64[..], sv_raw) { yjs::sv_decode(sv_raw[..], sv); }
        var msg: u8[>..] = [];
        yjs::encode_sync_step1(sv,msg);
        let output_issue = write_sync_output(out_path,msg[..]);
        if output_issue.len > 0 { return emit_err(as_json,output_issue,"Cannot write sync-step1 output"); }
        var sj = str("{\"action\":\"sync-step1\"");
        sync_output_fields(sj,"message",out_path,msg[..]);
        sync_vector(sj,rep);
        sj.push('}');
        emit_ok(as_json,sj[..],sj[..]);
        return 0;
    }
    if sub == "handle-message" {
        let inp = flag_val(argv, "--input");
        if inp.len == 0 { return emit_err(as_json, "use.office.usage", "handle-message requires --input <message.bin>"); }
        var msg_raw: u8[>..] = [];
        let issue = read_replica_input(inp,msg_raw,collab::MAX_MESSAGE + 32);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot read message input"); }
        let mtype, stype, poff, plen, okm = yjs::decode_sync_message(msg_raw[..]);
        if !okm || stype > yjs::SYNC_UPDATE { return emit_err(as_json, "office.collaboration.sync_message_invalid", "Invalid Yjs sync message"); }
        if mtype != yjs::MSG_SYNC {
            return emit_err(as_json,"office.collaboration.sync_message_unsupported","Expected a Yjs sync message");
        }
        var resp: u8[>..] = [];
        var applied: u8[>..] = [];
        if mtype == yjs::MSG_SYNC && stype == yjs::SYNC_STEP1 {
            // Peer sent SyncStep1(stateVector) -> respond with SyncStep2(updateV1)
            if identity || if_sv.len > 0 { return emit_err(as_json, "office.collaboration.sync_message_invalid", "SyncStep1 is read-only"); }
            var peer = yjs::StateVector { .. };
            let err = collab::decode_vector(msg_raw[poff..poff + plen], peer);
            if err.len > 0 { return emit_err(as_json, err, "Invalid SyncStep1 state vector"); }
            var upd_raw: u8[>..] = [];
            let diff_err = collab::diff_update(rep, peer, upd_raw);
            if diff_err.len > 0 { return emit_err(as_json, diff_err, "Cannot compute SyncStep2 update"); }
            yjs::encode_sync_step2(upd_raw[..], resp);
        } else if mtype == yjs::MSG_SYNC && (stype == yjs::SYNC_STEP2 || stype == yjs::SYNC_UPDATE) {
            var ub64: u8[>..] = [];
            yjs::b64_encode(msg_raw[poff..poff + plen], ub64);
            if !identity {
                return emit_err(as_json,"office.collaboration.sync_identity_required","Receiving updates requires an operation and actor identity");
            }
            if out_path.len > 0 { return emit_err(as_json,"office.collaboration.usage","Only sync-step1 returns a response file"); }
            let act = flag_val(argv,"--actor-id");
            let op = flag_val(argv,"--operation-id");
            let oka, replay, errc = collab::apply_binary_update(rep,ub64[..],act,op,requested,if_sv,true,scope);
            if !oka { return emit_err(as_json, replica_input_code(errc), "Failed to apply sync payload"); }
            if !replay && !collab::save_store(rep,store_path) {
                return emit_err(as_json,"office.collaboration.save_failed","Failed to persist sync payload");
            }
            binary_receipt(rep,op,replay,applied);
        }
        let output_issue = write_sync_output(out_path,resp[..]);
        if output_issue.len > 0 { return emit_err(as_json,output_issue,"Cannot write sync response"); }
        let kind = if stype == yjs::SYNC_STEP1 { "sync-step1" } else if stype == yjs::SYNC_STEP2 { "sync-step2" } else { "update" };
        var reply = str("{\"action\":\"handle-message\",\"kind\":\"",kind,
                        "\",\"messageType\":",mtype,",\"subType\":",stype,",\"apply\":");
        if applied.len == 0 { reply.append("null"); } else { reply.append(applied[..]); }
        sync_output_fields(reply,"response",out_path,resp[..]);
        sync_vector(reply,rep);
        reply.push('}');
        emit_ok(as_json,"Handled Yjs v1 sync message.",reply[..]);
        return 0;
    }
    if sub == "apply" {
        let inp = flag_val(argv, "--input");
        var raw_in: u8[>..] = [];
        let issue = read_replica_input(inp,raw_in);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot read update input"); }
        var ub64: u8[>..] = []; yjs::b64_encode(raw_in[..], ub64);
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        let oka, replay, errc = collab::apply_binary_update(rep, ub64[..], act, op, requested, if_sv,true,scope);
        if !oka { return emit_err(as_json, replica_input_code(errc), "Failed to apply update"); }
        if !replay && !collab::save_store(rep,store_path) {
            return emit_err(as_json,"office.collaboration.save_failed","Failed to persist update");
        }
        var receipt: u8[>..] = [];
        binary_receipt(rep,op,replay,receipt);
        emit_ok(as_json,"Applied Yjs v1 update.",receipt[..]);
        return 0;
    }
    if sub == "mutate" {
        var mut_raw: u8[>..] = [];
        let inline = has_flag(argv,"--mutation");
        if inline == has_flag(argv,"--mutation-input") {
            return emit_err(as_json,"office.collaboration.usage","Supply one of --mutation or --mutation-input");
        }
        if inline { mut_raw.append(flag_val(argv,"--mutation")); }
        else {
            let m_file = flag_val(argv, "--mutation-input");
            let issue = read_replica_input(m_file,mut_raw);
            if issue.len > 0 { return emit_err(as_json,issue,"Cannot read mutation input"); }
        }
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        var report = collab::MutationReport { .. };
        let okm,replay,errc = collab::mutate_replica(rep,mut_raw[..],act,op,requested,if_sv,true,report);
        if !okm { return emit_err(as_json,errc,"Typed collaboration mutation failed",replica_conflict(report)[..]); }
        if !replay && !collab::save_store(rep,store_path) {
            return emit_err(as_json,"office.collaboration.save_failed","Failed to persist mutation");
        }
        if report.structured {
            let data = typed_receipt(rep,op,mut_raw[..],report,replay,false);
            emit_ok(as_json,"Applied typed collaboration mutation.",data[..]);
            return 0;
        }
        var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
        emit_ok(as_json, "Applied typed collaboration mutation.",
            str("{\"action\":\"mutated\",\"replayed\":",replay,",\"duplicate\":",replay,splice_caret(report.caret)[..],",\"sequence\":",rep.sequence, ",\"stateVectorBase64\":", svj[..],
                ",\"frameCaret\":{\"frameSeq\":", rep.caret.frame_seq, ",\"anchorUtf16\":", rep.caret.anchor_utf16, ",\"headUtf16\":", rep.caret.head_utf16, "}}"));
        return 0;
    }
    if sub == "watch" {
        var streaming = false;
        for flag in split(mutation_schema::WATCH_STREAM_OPTIONS,' ') {
            if has_flag(argv,flag) { streaming = true; break; }
        }
        // A one-shot summary defaults to all events. A stream starts at the current cursor.
        var after_seq = if streaming { rep.sequence } else { 0 };
        let cursor = flag_val(argv,"--after-sequence");
        if cursor.len > 0 {
            let n,valid = parse_int(cursor);
            if !valid || n < 0 || starts_with(cursor,"-") {
                return emit_err(as_json,"office.collaboration.usage","Invalid watch option --after-sequence");
            }
            if n > rep.sequence {
                return emit_err(as_json,"office.collaboration.sequence_ahead","Cursor exceeds current replica sequence");
            }
            after_seq = n;
        }
        if streaming { return watch_replica(store_path,rep,argv,as_json,after_seq); }
        var evs: u8[>..] = [];
        var cnt = 0;
        for ev in rep.events {
            if ev.sequence <= after_seq { continue; }
            if cnt > 0 { evs.push(','); }
            var ac: u8[>..] = []; json::format_string(ac, ev.actor_id[..]);
            var oi: u8[>..] = []; json::format_string(oi, ev.op_id[..]);
            var ek: u8[>..] = []; json::format_string(ek, ev.kind[..]);
            evs.append("{\"sequence\":"); format(evs, ev.sequence);
            evs.append(",\"actorId\":"); evs.append(ac[..]);
            evs.append(",\"operationId\":"); evs.append(oi[..]);
            evs.append(",\"kind\":"); evs.append(ek[..]); evs.push('}');
            cnt++;
        }
        emit_ok(as_json, str("Events: ", cnt), str("{\"action\":\"watch\",\"events\":[", evs[..], "]}"));
        return 0;
    }
    if sub == "checkpoint" || sub == "leave" {
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        let ok, replay, errc = collab::checkpoint(rep,act,op,requested,sub == "leave",if_sv,scope);
        if !ok { return emit_err(as_json,errc,"Invalid checkpoint"); }
        if !replay && !collab::save_store(rep,store_path) {
            return emit_err(as_json,"office.collaboration.save_failed","Failed to persist checkpoint");
        }
        var receipt: u8[>..] = [];
        checkpoint_receipt(rep,sub == "leave",op,replay,receipt);
        emit_ok(as_json, str("Collaboration ", sub, " completed."),receipt[..]);
        return 0;
    }
    if sub == "serve" {
        let host_f = flag_val(argv, "--host");
        let host = if host_f.len > 0 { host_f } else { "127.0.0.1" };
        let port_f = flag_val(argv, "--port");
        let p_raw, okp = parse_int(port_f);
        let port: i32 = if okp && p_raw >= 0 && p_raw <= 65535 { p_raw as! i32 } else { 0 };
        let auth_tok = flag_val(argv, "--auth-token");
        let ms_f = flag_val(argv, "--max-sessions");
        let ms_raw, okm = parse_int(ms_f);
        let max_sessions: i64 = if okm && ms_raw >= 1 { ms_raw } else { 1 };
        let port_file = flag_val(argv, "--port-file");
        let oks, synced, bound_port = collab::ws_serve_replica(store_path, host, port, auth_tok, max_sessions, port_file);
        if !oks {
            return emit_err(as_json, "office.collaboration.ws_serve_failed", "WebSocket sync server failed or timed out");
        }
        emit_ok(as_json, str("Served ", synced, " WebSocket sync session(s) on port ", bound_port),
            str("{\"action\":\"serve\",\"sessionsSynced\":", synced, ",\"port\":", bound_port, "}"));
        return 0;
    }
    if sub == "sync-ws" {
        let url = flag_val(argv, "--url");
        if url.len == 0 {
            return emit_err(as_json, "use.office.usage", "collab sync-ws requires --url ws://host:port/path");
        }
        let auth_tok = flag_val(argv, "--auth-token");
        let oks, merged_bytes, errc = collab::ws_sync_replica(store_path, url, auth_tok);
        if !oks {
            return emit_err(as_json, errc, "WebSocket collaboration sync failed");
        }
        emit_ok(as_json, str("Synced via WebSocket (", merged_bytes, " bytes merged)."),
            str("{\"action\":\"sync-ws\",\"mergedBytes\":", merged_bytes, "}"));
        return 0;
    }
    return emit_err(as_json, "use.office.usage", str("Unknown collab subcommand: ", sub));
}
