namespace office_cli;
import std;
import os;
import json;
import koffice_collab;

struct ReplicaWatch {
    after: i64 = 0,
    poll_ms: i64 = 250,
    timeout_ms: i64 = 0,
    max_events: i64 = 0,
    include_updates: bool = false,
}

fn watch_replica(store: const u8[:], initial: const collab::ReplicaStore&, argv: const u8[:][:], as_json: bool, after: i64) -> i64 {
    var options = ReplicaWatch { after: after, include_updates: has_flag(argv, "--include-updates"), .. };
    for i in (argv.len / 2) {
        let flag = argv[2*i];
        if flag != "poll-ms" && flag != "timeout-ms" && flag != "max-events" { continue; }
        let n, valid = parse_int(argv[2*i+1]);
        if !valid || n < 0 || (flag == "poll-ms" && (n < 50 || n > 10000)) ||
           (flag == "timeout-ms" && (n == 0 || n > 86400000)) ||
           (flag == "max-events" && (n == 0 || n > 100000)) {
            return emit_err(as_json, "office.collaboration.usage", str("Invalid watch option --", flag));
        }
        if flag == "poll-ms" { options.poll_ms = n; }
        if flag == "timeout-ms" { options.timeout_ms = n; }
        if flag == "max-events" { options.max_events = n; }
    }
    install_cancel_handlers();
    if !replica_ready(store, initial, options, as_json) {
        return emit_err(as_json, "office.collaboration.invalid_store", "Invalid replica state vector");
    }
    let start = clock_ns()/1000000;
    var cursor = options.after;
    var count = 0;
    var current = initial.sequence;
    if !watch_batch(initial,options,cursor,count,as_json) {
        return emit_err(as_json, "office.collaboration.invalid_store", "Invalid replica snapshot");
    }
    var next = collab::ReplicaStore { .. };
    while options.max_events == 0 || count < options.max_events {
        var delay = options.poll_ms;
        if options.timeout_ms > 0 {
            let remaining = options.timeout_ms - (clock_ns()/1000000 - start);
            if remaining <= 0 { break; }
            delay = min(delay, remaining);
        }
        let wake = clock_ns()/1000000 + delay;
        while delay > 0 && !is_cancelled() {
            sleep_ms(min(100,delay));
            delay = wake - clock_ns()/1000000;
        }
        if is_cancelled() { break; }
        if options.timeout_ms > 0 && clock_ns()/1000000 - start >= options.timeout_ms { break; }
        if !collab::load_store(store, next) {
            return emit_err(as_json, "office.collaboration.store_not_found", "Cannot reload watched replica");
        }
        if next.artifact_id[..] != initial.artifact_id[..] || next.kind[..] != initial.kind[..] ||
           next.ns[..] != initial.ns[..] || next.client_id != initial.client_id ||
           next.actor_id[..] != initial.actor_id[..] || next.actor_kind[..] != initial.actor_kind[..] ||
           next.mode != initial.mode {
            return emit_err(as_json, "office.collaboration.document_mismatch", "Watched replica identity changed");
        }
        if next.sequence < cursor {
            return emit_err(as_json, "office.collaboration.sequence_ahead", "Watched replica sequence moved backwards");
        }
        if next.sequence == cursor { continue; }
        current = next.sequence;
        if !watch_batch(next,options,cursor,count,as_json) {
            return emit_err(as_json, "office.collaboration.invalid_store", "Invalid replica snapshot");
        }
    }
    let reason = if options.max_events > 0 && count == options.max_events { "max-events" }
        else if is_cancelled() { "signal" } else { "timeout" };
    if as_json {
        print("{\"schemaVersion\":1,\"type\":\"complete\",\"reason\":\"",reason,
              "\",\"cursorSequence\":",cursor,",\"currentSequence\":",current,",\"eventCount\":",count,"}");
    } else {
        print("Stopped collaboration watch: reason=",reason," cursor=",cursor," events=",count);
    }
    flush_stdout();
    return 0;
}

fn replica_ready(store: const u8[:], rep: const collab::ReplicaStore&, options: ReplicaWatch, as_json: bool) -> bool {
    var raw: u8[>..] = [];
    if !yjs::b64_decode(rep.sv_b64[..],raw) { return false; }
    if as_json {
        var path: u8[>..] = []; json::format_string(path, store);
        var artifact: u8[>..] = []; json::format_string(artifact, rep.artifact_id[..]);
        var kind: u8[>..] = []; json::format_string(kind, rep.kind[..]);
        var actor: u8[>..] = []; json::format_string(actor, rep.actor_id[..]);
        var timeout: u8[>..] = [];
        if options.timeout_ms > 0 { format(timeout, options.timeout_ms); } else { timeout.append("null"); }
        var maximum: u8[>..] = [];
        if options.max_events > 0 { format(maximum, options.max_events); } else { maximum.append("null"); }
        print("{\"schemaVersion\":1,\"type\":\"ready\",\"store\":",path[..],",\"artifactId\":",artifact[..],
              ",\"artifactKind\":",kind[..],",\"actorId\":",actor[..],",\"actorKind\":\"",rep.actor_kind[..],
              "\",\"mode\":\"",collab::mode_name(rep.mode),"\",\"startingSequence\":",options.after,
              ",\"cursorSequence\":",options.after,",\"checkpointSequence\":",collab::watch_checkpoint(rep),
              ",\"currentSequence\":",rep.sequence,",\"stateVectorBase64\":\"",rep.sv_b64[..],
              "\",\"stateVectorSha256\":\"",sha256_hex(raw[..])[..],"\",\"pollMs\":",options.poll_ms,
              ",\"timeoutMs\":",timeout[..],",\"maxEvents\":",maximum[..],",\"includeUpdates\":",options.include_updates,"}");
    } else {
        print("Watching collaboration replica ",store," from sequence ",options.after);
    }
    flush_stdout();
    return true;
}

fn watch_batch(rep: const collab::ReplicaStore&, options: ReplicaWatch, cursor: i64&, count: i64&, as_json: bool) -> bool {
    let checkpoint = collab::watch_checkpoint(rep);
    if cursor < checkpoint {
        if !replica_reset(rep,cursor,options.include_updates,as_json) { return false; }
        cursor = rep.sequence;
        count++;
        return true;
    }
    while !is_cancelled() && cursor < rep.sequence && (options.max_events == 0 || count < options.max_events) {
        replica_update(rep,cursor-checkpoint,options.include_updates,as_json);
        cursor++;
        count++;
    }
    return true;
}

fn replica_update(rep: const collab::ReplicaStore&, index: i64, include_updates: bool, as_json: bool) {
    let entry = rep.watch_updates[index];
    let rec = rep.receipts[entry.receipt];
    let delta = collab::watch_delta(rep,index);
    let kind = if rec.action[..] == "applied" { "synchronize" } else { "mutate" };
    if as_json {
        var out: u8[>..] = [];
        format(out,"{\"schemaVersion\":1,\"type\":\"update\",\"sequence\":",rec.sequence,
               ",\"cursorSequence\":",rec.sequence,",\"operationId\":");
        json::format_string(out,rec.op_id[..]);
        format(out,",\"operationKind\":\"",kind,"\",\"actorId\":");
        json::format_string(out,rec.actor_id[..]);
        format(out,",\"actorKind\":\"",rep.actor_kind[..],"\",\"mode\":\"",collab::mode_name(rep.mode),"\",\"artifactId\":");
        json::format_string(out,rep.artifact_id[..]);
        out.append(",\"artifactKind\":");
        json::format_string(out,rep.kind[..]);
        format(out,",\"payloadSha256\":\"",entry.payload[..],"\",\"updateBytes\":",delta.len,
               ",\"updateSha256\":\"",rec.update_hash[..],"\",\"beforeStateVectorSha256\":\"",entry.before[..],
               "\",\"afterStateVectorSha256\":\"",entry.after[..],"\"");
        if entry.origin.kind.len > 0 {
            out.append(",\"origin\":");
            collab::format_origin(out,entry.origin);
        }
        if include_updates {
            var encoded: u8[>..] = [];
            yjs::b64_encode(delta,encoded);
            format(out,",\"updateBase64\":\"",encoded[..],"\"");
        }
        print(out[..],"}");
    } else {
        print("update sequence=",rec.sequence," operation=",rec.op_id[..]," actor=",rec.actor_id[..]," bytes=",delta.len);
    }
    flush_stdout();
}

fn replica_reset(rep: const collab::ReplicaStore&, cursor: i64, include_updates: bool, as_json: bool) -> bool {
    var raw: u8[>..] = [];
    if !yjs::b64_decode(rep.last_update_b64[..],raw) { return false; }
    if as_json {
        var update: u8[>..] = [];
        if include_updates {
            update.append(",\"updateBase64\":\""); update.append(rep.last_update_b64[..]); update.push('"');
        }
        print("{\"schemaVersion\":1,\"type\":\"reset\",\"reason\":\"history-compacted\",\"requestedAfterSequence\":",cursor,
              ",\"checkpointSequence\":",collab::watch_checkpoint(rep),",\"sequence\":",rep.sequence,",\"cursorSequence\":",rep.sequence,
              ",\"updateBytes\":",raw.len,",\"updateSha256\":\"",sha256_hex(raw[..])[..],"\"",update[..],"}");
    } else {
        print("reset sequence=",rep.sequence," checkpoint=",collab::watch_checkpoint(rep)," bytes=",raw.len," reason=history-compacted");
    }
    flush_stdout();
    return true;
}
