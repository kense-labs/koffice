// Desktop sessions use sequenced, authenticated document operations. This
// local transport is distinct from the Yjs protocol used by CLI and MCP.
namespace room;
import std;
import os;
import net;
import json;
import hex;
import text.unicode;
import koffice_policy;
import .replica;
import .transport;

const MAX_LOG: i64 = 4194304;
// One MiB of JSON commands can double in size inside the event's JSON string.
const MAX_BATCH: i64 = 1048576;
const MAX_INPUT: i64 = MAX_BATCH*2+4096;
const MAX_EVENTS: i64 = 2048;
const SYNC: i64 = 0;
const RESTORE: i64 = 9;
const SPLICE: i64 = 10;
const REPLACE: i64 = 11;
const NOTES: i64 = 12;
const FORMAT: i64 = 13;
const PASTE: i64 = 14;
const FILL: i64 = 15;
const REVIEW_BATCH: i64 = 16;

// Keep single-cell events compatible with old journals. Rectangles are
// 1-based in each dimension and encoded in delta for the two new events.
fn extent(kind: i64, delta: i64) -> i64, i64 {
    if kind != PASTE && kind != FILL { return 1,1; }
    if delta < 1 || delta > 1048576 { return 0,0; }
    return (delta-1)/1024 + 1,(delta-1)%1024 + 1;
}

const DEFAULT_DRAFT_SECONDS: i64 = 28800;
const MAX_DRAFT_SECONDS: i64 = 86400;
const MAX_MEMBERS: i64 = 64;
const OWNER: i64 = 4;

struct Member {
    name: u8[..64] = "",
    role: i64 = 0,
    secret: u8[..128] = "",
    seen: i64 = 0,
    draft_seconds: i64 = 0,
}

struct Client {
    endpoint: room_transport::Endpoint = room_transport::Endpoint { .. },
    source_key: u8[..64] = "",
    port: i32 = 0,
    account: u8[..64] = "",
    role: i64 = 0,
    revision: i64 = 0,
    id: u8[..32] = "",
    online: bool = false,
    people: u8[..1024] = "",
    last_actor: u8[..64] = "",
    last_change: i64 = 0,
    last_poll: i64 = 0,
    next_id: u8[..64] = "",
    expected_output: u8[..64] = "",
    approval_expires: i64 = 0,
    controlled: bool = false,
    credential: u8[..128] = "",
    draft_write: bool = false,
    draft_seconds: i64 = 0,
    draft_start: i64 = 0,
    draft_wall: i64 = 0,
}

struct Event {
    kind: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    delta: i64 = 0,
    sheet: i64 = 0,
    rev: i64 = 0,
    time: i64 = 0,
    actor: u8[..64] = "",
    id: u8[..64] = "",
}

fn role_name(role: i64) -> const u8[:] {
    if role == OWNER { return "owner"; }
    return collab::mode_name(role);
}

fn valid_string(s: const u8[:], low: i64, high: i64) -> bool {
    if s.len < low || s.len > high || !unicode::valid_utf8(s) { return false; }
    for ch in s { if ch < 32 || ch == 127 { return false; } }
    return true;
}

fn load_members(path: const u8[:], out: Member[>..]&, controlled: bool = false) -> bool {
    out.clear();
    var raw: u8[>..] = [];
    if stat_size(path,true) > 65536 || !read_file(path,raw) { return false; }
    var reader = json::reader(raw[..]);
    var owners = 0;
    json::each_element(reader) {
        let start = reader.pos;
        json::skip(reader);
        var pool: u8[>..] = [];
        var nodes: json::Node[>..] = [];
        let n, err = json::parse(raw[start..reader.pos],nodes,pool);
        if err.len != 0 || out.len >= MAX_MEMBERS { return false; }
        let who, a = json::as_string(json::member(n,"actor"));
        let key, b = json::as_string(json::member(n,"token"));
        let role, c = json::as_string(json::member(n,"role"));
        if !a || !b || !c || !valid_string(who,1,64) || !valid_string(key,16,128) || contains(who, ',') { return false; }
        if role != "owner" && role != "edit" && role != "comment" && role != "view" { return false; }
        for m in out { if m.name[..] == who || key == m.secret[..] { return false; } }
        var entry = Member { role: if role == "owner" { OWNER } else { collab::parse_mode(role) }, .. };
        if json::member(n,"offlineDrafts") {
            let allow, valid = json::as_bool(json::member(n,"offlineDrafts"));
            if !controlled || !valid { return false; }
            if allow { entry.draft_seconds = DEFAULT_DRAFT_SECONDS; }
        }
        if json::member(n,"offlineDraftSeconds") {
            let ttl, valid = json::as_i64(json::member(n,"offlineDraftSeconds"));
            if !valid || ttl < 1 || ttl > MAX_DRAFT_SECONDS || entry.draft_seconds == 0 { return false; }
            entry.draft_seconds = ttl;
        }
        if entry.role < collab::MODE_EDIT { entry.draft_seconds = 0; }
        if entry.role == OWNER { owners++; }
        entry.name.append(who);
        entry.secret.append(key);
        out.push(entry);
    }
    return json::finish(reader) && owners == 1;
}

fn can_submit(role: i64, kind: i64, is_pdf: bool) -> bool {
    if role < 0 || role > OWNER || role == collab::MODE_SUGGEST || kind < 0 || kind > REVIEW_BATCH { return false; }
    if kind == SYNC { return true; }
    if kind == RESTORE { return role == OWNER; }
    let comment = kind == 6 || kind == 7 || (is_pdf && kind == 1);
    return policy::collab_mode_allows_op(min(role, collab::MODE_EDIT), if comment { collab::MODE_COMMENT } else { collab::MODE_EDIT });
}

// Clients must export into their own copy. Only a digest of the local
// canonical filename crosses the loopback connection.
fn may_export(s: const Client&, path: const u8[:]) -> bool {
    if s.port == 0 || path.len == 0 || !file_exists(path) { return true; }
    var resolved: u8[>..] = [];
    return s.source_key.len == 64 && realpath(path,resolved) &&
        collab::sha256_hex_bytes(resolved[..])[..] != s.source_key[..];
}

fn new_id(out: u8[>..]&) -> bool {
    var entropy: u8[16] = [0;16];
    if !random_bytes(entropy[..]) { return false; }
    out.clear();
    hex::encode(out,entropy[..]);
    return true;
}

fn encode_event(e: Event, text: const u8[:], out: u8[>..]&) {
    format(out,"{\"kind\":",e.kind,",\"row\":",e.row,",\"col\":",e.col,",\"sheet\":",e.sheet,",\"delta\":",e.delta,
        ",\"rev\":",e.rev,",\"time\":",e.time,",\"actor\":");
    json::format_string(out,e.actor[..]);
    out.append(",\"id\":");
    json::format_string(out,e.id[..]);
    out.append(",\"text\":");
    json::format_string(out,text);
    out.push('}');
}

fn decode_event(raw: const u8[:], e: Event&, text: u8[>..]&) -> bool {
    text.clear();
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let n, err = json::parse(raw,nodes,buf);
    if err.len != 0 { return false; }
    let kind, a = json::as_i64(json::member(n,"kind"));
    let row, b = json::as_i64(json::member(n,"row"));
    let col, c = json::as_i64(json::member(n,"col"));
    let delta, d = json::as_i64(json::member(n,"delta"));
    let sheet, f = json::as_i64(json::member(n,"sheet"));
    let rev, g = json::as_i64(json::member(n,"rev"));
    let time, h = json::as_i64(json::member(n,"time"));
    let actor, i = json::as_string(json::member(n,"actor"));
    let id, j = json::as_string(json::member(n,"id"));
    let payload, k = json::as_string(json::member(n,"text"));
    if !a || !b || !c || !d || !f || !g || !h || !i || !j || !k { return false; }
    let limit = if kind == REVIEW_BATCH { MAX_BATCH + 65 } else { 16384 };
    if !valid_string(actor,0,64) || !valid_string(id,1,64) || rev < 0 || rev > MAX_EVENTS || payload.len > limit ||
        !unicode::valid_utf8(payload) || contains(payload,0) || row < 0 || row > 2147483647 || col < 0 || col > (if kind == SPLICE || kind == REPLACE || kind == FORMAT { 16777216 } else { 16383 }) ||
        sheet < 0 || sheet > 4096 || delta < -360 || delta > (if kind == SPLICE || kind == FORMAT { 16777216 }
            else if kind == FILL || kind == PASTE { 1048576 } else { 360 }) || kind < 0 || kind > REVIEW_BATCH { return false; }
    if kind == REVIEW_BATCH && (row != 0 || col != 0 || sheet != 0 || delta != 0 ||
        id.len != 64 || payload.len <= 65 || payload[64] != '\n') { return false; }
    let rows,cols = extent(kind,delta);
    if rows == 0 || rows * cols > 1024 { return false; }
    e = Event { kind: kind, row: row, col: col, delta: delta, sheet: sheet, rev: rev, time: time, .. };
    e.actor.append(actor);
    e.id.append(id);
    text.append(payload);
    return true;
}

// A frame is a decimal byte count, LF and exactly that many bytes.
fn send(fd: i64, payload: const u8[:]) -> bool {
    let header = str(payload.len,"\n");
    for i in 2 {
        let data = if i == 0 { header[..] } else { payload };
        var pos = 0;
        while pos < data.len {
            let n = net::write(fd,data[pos..]);
            if n <= 0 { return false; }
            pos += n;
        }
    }
    return true;
}

fn receive(fd: i64, limit: i64, out: u8[>..]&) -> bool {
    out.clear();
    let start = clock_ns();
    var size = 0;
    for _ in 10 {
        var b: u8[>..] = [];
        if net::read(fd,b,1) != 1 { return false; }
        if b[0] == '\n' {
            if size == 0 || size > limit { return false; }
            while out.len < size {
                if clock_ns() - start > 2000000000 || net::read(fd,out,min(65536,size - out.len)) <= 0 { return false; }
            }
            return true;
        }
        if b[0] < '0' || b[0] > '9' { return false; }
        size = size * 10 + (b[0] - '0');
    }
    return false;
}

fn exchange(client: Client, fingerprint: const u8[:], e: Event, text: const u8[:], response: u8[>..]&) -> bool {
    var secret: u8[>..] = [];
    defer secure_zero(secret[..]);
    if client.controlled {
        if client.endpoint.host.len == 0 || client.endpoint.authority.len == 0 { return false; }
        secret.append(client.credential[..]);
    } else if !env("KOFFICE_ROOM_TOKEN",secret) { return false; }
    if !valid_string(secret[..],16,128) { return false; }
    var req: u8[>..] = [];
    defer secure_zero(req[..]);
    format(req,secret[..],"\n",fingerprint,"\n",client.id[..],"\n");
    if client.controlled {
        req.append("CONTROL1\n");
        if client.draft_write { req.append("DRAFT1\n"); }
    }
    if client.expected_output.len > 0 {
        if e.kind == SYNC || client.expected_output.len != 64 || client.account.len == 0 { return false; }
        // Non-JSON prefix keeps legacy servers from ignoring the preconditions.
        format(req,"REVIEW1\n",client.expected_output[..],"\n");
        var guarded = e;
        guarded.actor = client.account;
        guarded.time = client.approval_expires;
        encode_event(guarded,text,req);
    } else if client.controlled && client.draft_write {
        var guarded = e;
        guarded.actor = client.account;
        encode_event(guarded,text,req);
    } else {
        encode_event(e,text,req);
    }
    if req.len > MAX_INPUT { return false; }
    if client.endpoint.host.len > 0 || client.endpoint.authority.len > 0 {
        return room_transport::exchange(client.endpoint,client.port,req[..],MAX_LOG+8192,response);
    }
    let fd = net::connect_tcp("127.0.0.1",client.port,400);
    if fd <= 0 { return false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd,1500,1500);
    return send(fd,req[..]) && receive(fd,MAX_LOG + 8192,response);
}
