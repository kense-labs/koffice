namespace office_cli;
import std;
import os;
import term;
import json;
import koffice_collab;
import .collab_session_messages;

fn session_streaming(argv: const u8[:][:]) -> bool {
    return has_flag(argv,"--poll-ms") || has_flag(argv,"--timeout-ms") || has_flag(argv,"--actor-name") ||
           has_flag(argv,"--actor-color") || has_flag(argv,"--actor-avatar-url");
}

fn run_session(path: const u8[:], r: collab::ReplicaStore&, mode: const u8[:], argv: const u8[:][:], as_json: bool) -> i64 {
    if !as_json { return emit_err(false,"office.collaboration.usage","Streaming collaboration sessions require --json"); }
    if !term::uses_vt_input() {
        return emit_err(true,"office.collaboration.session_unsupported","Session polling requires POSIX standard input");
    }
    let poll, valid_poll = parse_int(if has_flag(argv,"--poll-ms") { flag_val(argv,"--poll-ms") } else { "100" });
    let timeout, valid_timeout = parse_int(if has_flag(argv,"--timeout-ms") { flag_val(argv,"--timeout-ms") } else { "0" });
    if !valid_poll || poll < 50 || poll > 10000 || !valid_timeout || timeout > 86400000 ||
       (has_flag(argv,"--timeout-ms") && timeout < 1) {
        return emit_err(true,"office.collaboration.usage","Invalid session poll interval or timeout");
    }
    if r.client_id <= 0 || r.client_id > collab::MAX_CLIENT {
        return emit_err(true,"office.collaboration.client_id_invalid","Expected a non-zero 53-bit client ID");
    }
    let name = flag_val(argv,"--actor-name");
    let color = flag_val(argv,"--actor-color");
    let avatar = flag_val(argv,"--actor-avatar-url");
    if name.len == 0 && (color.len > 0 || avatar.len > 0) {
        return emit_err(true,"office.collaboration.usage","An actor color or avatar requires --actor-name");
    }
    let access = min(r.mode,collab::parse_mode(mode));
    var p = collab::Presence { .. };
    let invalid = collab::start_presence(p,r,access,name,color,avatar);
    if invalid.len > 0 { return emit_err(true,invalid,"Cannot initialize session Presence"); }
    install_cancel_handlers();
    var ready: u8[>..] = [];
    ready.append("{\"schemaVersion\":1,\"type\":\"ready\",\"store\":");
    json::format_string(ready,path); ready.push(',');
    collab::session_header(r,ready);
    ready.append(",\"actorId\":"); json::format_string(ready,r.actor_id[..]);
    format(ready,",\"actorKind\":\"",r.actor_kind[..],"\",\"mode\":\"",collab::mode_name(access),
           "\",\"clientId\":",p.client,",\"replicaClientId\":",r.client_id,",\"presenceEnabled\":",p.clock > 0,",\"actorName\":");
    if p.clock > 0 { json::format_string(ready,name); } else { ready.append("null"); }
    format(ready,",\"startingSequence\":",r.sequence,",\"cursorSequence\":",r.sequence,",\"pollMs\":",poll,",\"timeoutMs\":");
    if timeout > 0 { format(ready,timeout); } else { ready.append("null"); }
    print(ready[..],"}");
    outbound_message(r,p.client,"initial-connect","sync-step-1",r.sv_b64[..]);
    if p.clock > 0 { outbound_presence(r,p,"initial-connect"); }

    let reason,err = session_loop(path,r,p,mode,poll,timeout);
    if err.len > 0 {
        print("{\"schemaVersion\":1,\"type\":\"error\",\"error\":{\"code\":\"",err,"\",\"message\":\"Collaboration session failed\"}}");
        flush_stdout();
        return 1;
    }
    if p.clock > 0 { outbound_presence(r,p,"disconnect"); }
    print("{\"schemaVersion\":1,\"type\":\"complete\",\"reason\":\"",reason,"\",\"cursorSequence\":",r.sequence,"}");
    flush_stdout();
    return 0;
}

fn session_loop(path: const u8[:], r: collab::ReplicaStore&, p: collab::Presence&, mode: const u8[:],
                poll: i64, timeout: i64) -> const u8[:],const u8[:] {
    let start = clock_ns()/1000000;
    var next = start + poll;
    var chunk: u8[16384] = [0;16384];
    var line: u8[>..] = [];
    loop {
        if is_cancelled() { return "signal",""; }
        let now = clock_ns()/1000000;
        if timeout > 0 && now-start >= timeout { return "timeout",""; }
        if now >= next {
            let err = poll_session(path,r,p.client);
            if err.len > 0 { return "",err; }
            next = clock_ns()/1000000 + poll;
            continue;
        }
        var wait = min(100,next-now);
        if timeout > 0 { wait = min(wait,timeout-(now-start)); }
        // Poll fd 0 directly. A blocking read_line would stop timeout and
        // replica polling whenever a host sends only part of a JSON record.
        let count = term::read_raw(chunk[..],wait as i32);
        if count < 0 {
            if line.len > 0 {
                let close,err = session_record(path,r,p,mode,line[..]);
                if err.len > 0 { return "",err; }
                if close { return "host-close",""; }
            }
            return "stdin-eof","";
        }
        var offset = 0;
        for i in 0..count {
            if chunk[i] != '\n' { continue; }
            if line.len + i-offset > collab::MAX_RECORD { return "","office.collaboration.input_too_large"; }
            line.append(chunk[offset..i]);
            let close,err = session_record(path,r,p,mode,line[..]);
            if err.len > 0 { return "",err; }
            if close { return "host-close",""; }
            offset = i+1;
            line.clear();
        }
        if line.len + count-offset > collab::MAX_RECORD { return "","office.collaboration.input_too_large"; }
        line.append(chunk[offset..count]);
    }
}
