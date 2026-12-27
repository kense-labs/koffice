namespace collab;
import std;
import os;
import json;
import text.unicode;
import koffice_grapheme;
import .session_model;

struct PresencePeer {
    client: i64 = 0,
    clock: i64 = 0,
    offset: i64 = 0,
    size: i64 = 0,
}

// Awareness belongs to a connection, never to the persistent ReplicaStore.
root struct Presence {
    client: i64 = 0,
    clock: i64 = 0,
    profile: u8[>..] = [],
    state: u8[>..] = [],
    peers: PresencePeer[>..] = [],
    pool: u8[>..] = [],
}

fn presence_string(value: const u8[:], limit: i64 = 256) -> bool {
    return value.len > 0 && trim(value) == value && unicode::valid_utf8(value) && grapheme::utf16_len(value) <= limit;
}

fn presence_optional(node: json::Node?, key: const u8[:], limit: i64 = 256) -> bool {
    return json::member(node,key) == null || presence_string(session_text(node,key),limit);
}

fn presence_activity(activity: const u8[:]) -> bool {
    return activity == "active" || activity == "idle" || activity == "away";
}

fn positions(node: json::Node?, names: const u8[:]) -> bool {
    for key in split(names,' ') {
        let n = j_i64(json::member(node,key),-1);
        if n < 0 || n > MAX_CLIENT { return false; }
    }
    return true;
}

fn valid_location(node: json::Node?, kind: const u8[:]) -> bool {
    guard node else { return true; }
    if session_text(node,"kind") != kind { return false; }
    if kind == "document" { return session_members(node,"kind anchor head") && positions(node,"anchor head"); }
    if kind == "markdown" {
        let surface = session_text(node,"surface");
        return session_members(node,"kind anchor head surface") && positions(node,"anchor head") &&
            (json::member(node,"surface") == null || surface == "source" || surface == "visual");
    }
    if kind == "pdf" {
        return session_members(node,"kind pageIndex annotationId") && positions(node,"pageIndex") &&
               presence_optional(node,"annotationId");
    }
    if kind == "presentation" {
        if !session_members(node,"kind slideId elementIds") || !presence_string(session_text(node,"slideId")) { return false; }
        let ids = json::member(node,"elementIds");
        guard ids else { return false; }
        match ids.val { Arr a => { if a.count > 128 { return false; } }, _ => { return false; }, }
        var index = 0;
        json::each(ids) { element =>
            let value,ok = json::as_string(element);
            if !ok || !presence_string(value) { return false; }
            var i = 0;
            json::each(ids) { other =>
                let text,_ = json::as_string(other);
                if i < index && text == value { return false; }
                i++;
            }
            index++;
        }
        return true;
    }
    if kind != "spreadsheet" || !session_members(node,"kind sheetId ranges activeCell") ||
       !presence_string(session_text(node,"sheetId")) { return false; }
    let active = json::member(node,"activeCell");
    if active && (!session_members(active,"row column") || !positions(active,"row column")) { return false; }
    let ranges = json::member(node,"ranges");
    guard ranges else { return false; }
    match ranges.val { Arr a => { if a.count < 1 || a.count > 64 { return false; } }, _ => { return false; }, }
    json::each(ranges) { rect =>
        let names = "startRow startColumn endRow endColumn";
        if !session_members(rect,names) || !positions(rect,names) ||
           j_i64(json::member(rect,"startRow"),-1) > j_i64(json::member(rect,"endRow"),-1) ||
           j_i64(json::member(rect,"startColumn"),-1) > j_i64(json::member(rect,"endColumn"),-1) { return false; }
    }
    return true;
}

// Re-encode only validated Presence values so embedded newlines cannot split JSONL.
recursive fn write_presence_value(node: json::Node?, out: u8[>..]&) {
    guard node else { return; }
    match node.val {
        Int n => { format(out,n.v); },
        Str s => { json::format_string(out,s.s); },
        Obj => {
            out.push('{');
            var c = node.first;
            while c {
                json::format_key(out,c.key);
                write_presence_value(c,out);
                c .= c.next;
                if c { out.push(','); }
            }
            out.push('}');
        },
        Arr => {
            out.push('[');
            var c = node.first;
            while c {
                write_presence_value(c,out);
                c .= c.next;
                if c { out.push(','); }
            }
            out.push(']');
        },
        _ => {},
    }
}

fn local_presence(p: Presence&, kind: const u8[:], activity: const u8[:], location: json::Node?) -> bool {
    if !presence_activity(activity) || !valid_location(location,kind) { return false; }
    p.state.clear();
    format(p.state,p.profile[..],",\"activity\":\"",activity,"\"");
    if location { p.state.append(",\"location\":"); write_presence_value(location,p.state); }
    p.state.push('}');
    p.clock++;
    return true;
}

fn start_presence(p: Presence&, rep: const ReplicaStore&, mode: i64,
                  name: const u8[:], color: const u8[:], avatar: const u8[:]) -> const u8[:] {
    p.client = rep.client_id;
    if name.len == 0 { return ""; }
    if !presence_string(name) || (color.len > 0 && !presence_string(color,64)) ||
       (avatar.len > 0 && !presence_string(avatar,2048)) { return INVALID_PRESENCE; }
    p.client = fresh_client(rep.client_id);
    if p.client == 0 { return "office.collaboration.session_failed"; }
    p.profile.push('{'); session_header(rep,p.profile);
    format(p.profile,",\"presenceId\":\"",p.client,":native:",getpid(),":1\",\"actor\":{\"id\":");
    json::format_string(p.profile,rep.actor_id[..]);
    p.profile.append(",\"name\":"); json::format_string(p.profile,name);
    if color.len > 0 { p.profile.append(",\"color\":"); json::format_string(p.profile,color); }
    if avatar.len > 0 { p.profile.append(",\"avatarUrl\":"); json::format_string(p.profile,avatar); }
    format(p.profile,",\"kind\":\"",rep.actor_kind[..],"\"},\"mode\":\"",mode_name(mode),"\"");
    if !local_presence(p,rep.kind[..],"active",null) { return INVALID_PRESENCE; }
    return "";
}

fn awareness_payload(p: const Presence&, disconnect: bool, out: u8[>..]&) {
    var raw: u8[>..] = [];
    yjs::write_var_uint(raw,1);
    yjs::write_var_uint(raw,p.client);
    yjs::write_var_uint(raw,p.clock + (if disconnect { 1 } else { 0 }));
    if disconnect { yjs::write_var_string(raw,"null"); }
    else { yjs::write_var_string(raw,str("{\"asterOffice\":",p.state[..],"}")[..]); }
    yjs::b64_encode(raw[..],out);
}

fn remote_presence(rep: const ReplicaStore&, raw: const u8[:], state: u8[>..]&) -> const u8[:] {
    if !unicode::valid_utf8(raw) { return INVALID_AWARENESS; }
    var nodes: json::Node[>..] = []; var buf: u8[>..] = [];
    let root,err = json::parse(raw,nodes,buf);
    if err.len > 0 || !session_members(root,"asterOffice") { return INVALID_AWARENESS; }
    let value = json::member(root,"asterOffice");
    if !session_members(value,"protocol version artifactId artifactKind namespace presenceId actor mode activity location") ||
       session_text(value,"protocol") != ycrdt::PROTOCOL_NAME || j_i64(json::member(value,"version"),0) != 1 ||
       !session_identity(rep,value) { return INVALID_PRESENCE; }
    let actor = json::member(value,"actor");
    let role = session_text(actor,"kind");
    if !session_members(actor,"id name kind color avatarUrl") || !presence_string(session_text(actor,"id")) ||
       !presence_string(session_text(actor,"name")) || !presence_optional(actor,"color",64) ||
       !presence_optional(actor,"avatarUrl",2048) || (role != "agent" && role != "human" && role != "system") ||
       !presence_string(session_text(value,"presenceId")) || parse_mode(session_text(value,"mode")) < 0 ||
       !presence_activity(session_text(value,"activity")) || !valid_location(json::member(value,"location"),rep.kind[..]) {
        return INVALID_PRESENCE;
    }
    write_presence_value(value,state);
    return "";
}

fn forget_presence(p: Presence&, client: i64) -> bool {
    var changed = false;
    for i in p.peers.len {
        if (client == 0 || p.peers[i].client == client) && p.peers[i].size > 0 {
            p.peers[i].size = 0;
            changed = true;
        }
    }
    return changed;
}

fn receive_presence(p: Presence&, rep: const ReplicaStore&, sender: i64, raw: const u8[:]) -> bool,const u8[:] {
    if sender == p.client { return false,""; }
    var pos = 0;
    let count,a = yjs::read_var_uint(raw,pos);
    let client,b = yjs::read_var_uint(raw,pos);
    let clock,c = yjs::read_var_uint(raw,pos);
    let start,size,d = yjs::read_var_bytes_range(raw,pos);
    if !a || !b || !c || !d || count != 1 || client != sender || clock > 4294967295 || pos != raw.len {
        return false,INVALID_AWARENESS;
    }
    let body = raw[start..start+size];
    var state: u8[>..] = [];
    if body != "null" {
        let err = remote_presence(rep,body,state);
        if err.len > 0 { return false,err; }
    }
    var i = 0;
    while i < p.peers.len && p.peers[i].client < client { i++; }
    if i == p.peers.len || p.peers[i].client != client {
        p.peers.push(PresencePeer { .. });
        var j = p.peers.len-1;
        while j > i { p.peers[j] = p.peers[j-1]; j--; }
        p.peers[i] = PresencePeer { client: client, .. };
    }
    let prior = p.peers[i];
    if clock < prior.clock || (clock == prior.clock && (state.len > 0 || prior.size == 0)) { return false,""; }
    let changed = state[..] != p.pool[prior.offset..prior.offset+prior.size];
    // Reclaim replaced state; only the latest clock survives a tombstone.
    var compact: u8[>..] = [];
    for j in p.peers.len {
        let entry = p.peers[j];
        p.peers[j].offset = compact.len;
        if j == i {
            p.peers[j].clock = clock;
            p.peers[j].size = state.len;
            compact.append(state[..]);
        } else { compact.append(p.pool[entry.offset..entry.offset+entry.size]); }
    }
    p.pool.clear(); p.pool.append(compact[..]);
    return changed,"";
}

fn participant(client: i64, local: bool, state: const u8[:], out: u8[>..]&) {
    if out[out.len-1] != '[' { out.push(','); }
    format(out,"{\"clientId\":",client,",\"local\":",local,",",state[1..]);
}

fn presence_snapshot(p: const Presence&, out: u8[>..]&) {
    format(out,"{\"localClientId\":",p.client,",\"participants\":[");
    var local = false;
    for peer in p.peers {
        if !local && p.client < peer.client { participant(p.client,true,p.state[..],out); local = true; }
        if peer.size > 0 { participant(peer.client,false,p.pool[peer.offset..peer.offset+peer.size],out); }
    }
    if !local { participant(p.client,true,p.state[..],out); }
    out.append("]}");
}
