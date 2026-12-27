// Pure-K RFC 6455 WebSocket Collaboration Sync Server & Client.
// Uses stdlib `net` (TCP sockets) + `net.ws` (RFC 6455 framing & SHA-1 Sec-WebSocket-Accept)
// + Yjs v1 binary SyncStep1/SyncStep2/SyncUpdate + Awareness protocol with Bearer auth guard.
namespace collab;
import std;
import os;
import net;
import net.ws;
import koffice_policy;
import .yjs_v1;
import .crdt;
import .replica_store;

const WS_MAX_FRAME_BYTES: i64 = 4194304; // 4 MiB hard ceiling

fn ws_write_all(fd: i64, data: const u8[:]) -> bool {
    var off = 0;
    while off < data.len {
        let n = net::write(fd, data[off..]);
        if n <= 0 { return false; }
        off += n;
    }
    return true;
}

// Read from TCP socket into `buf` until `needle` appears or cap/timeout is reached.
fn ws_read_until(fd: i64, needle: const u8[:], max_bytes: i64, buf: u8[>..]&) -> bool {
    buf.clear();
    while buf.len < max_bytes {
        let p = net::poll_read(fd, 5000);
        if p <= 0 { return false; }
        let n = net::read(fd, buf, min(4096, max_bytes - buf.len));
        if n <= 0 { return false; }
        if find(buf[..], needle) >= 0 { return true; }
    }
    return false;
}

// Case-insensitive HTTP header lookup returning trimmed value after `Name:`.
fn ws_http_header(hdrs: const u8[:], name_lower: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos = 0;
    while pos < hdrs.len {
        let nl = find(hdrs[pos..], "\n");
        let end = if nl >= 0 { pos + nl } else { hdrs.len };
        var line = hdrs[pos..end];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        let colon = find(line, ":");
        if colon > 0 && colon == name_lower.len {
            var match_ok = true;
            for i in colon {
                let c = line[i];
                let lc = if c >= 'A' && c <= 'Z' { c + 32 } else { c };
                if lc != name_lower[i] { match_ok = false; break; }
            }
            if match_ok {
                out.append(trim(line[colon + 1..]));
                return true;
            }
        }
        pos = end + 1;
    }
    return false;
}

// Read one complete RFC 6455 WebSocket frame from socket + carry buffer.
fn ws_recv_frame(fd: i64, rx: u8[>..]&, frame: ws::Frame&) -> bool {
    loop {
        if rx.len > 0 {
            let st = ws::decode_frame(rx[..], WS_MAX_FRAME_BYTES, frame);
            if st < 0 { return false; }
            if st == 1 {
                if !policy::ws_frame_size_bounded(frame.payload.len, WS_MAX_FRAME_BYTES) { return false; }
                let rem = rx.len - frame.consumed;
                for i in rem { rx[i] = rx[frame.consumed + i]; }
                rx.resize(rem, 0);
                return true;
            }
        }
        let pr = net::poll_read(fd, 5000);
        if pr <= 0 { return false; }
        let n = net::read(fd, rx, 65536);
        if n <= 0 { return false; }
        if rx.len > WS_MAX_FRAME_BYTES + 64 { return false; }
    }
}

fn ws_send_binary(fd: i64, payload: const u8[:], masked: bool) -> bool {
    if !policy::ws_frame_size_bounded(payload.len, WS_MAX_FRAME_BYTES) { return false; }
    var wire: u8[>..] = [];
    let mkey: u8[4] = [0x37, 0xFA, 0x21, 0x3D];
    ws::encode_frame(ws::OP_BINARY, payload, true, masked, mkey, wire);
    return ws_write_all(fd, wire[..]);
}

fn ws_send_close(fd: i64, masked: bool) -> bool {
    var wire: u8[>..] = [];
    let mkey: u8[4] = [0x11, 0x22, 0x33, 0x44];
    ws::encode_close(1000, "done", masked, mkey, wire);
    return ws_write_all(fd, wire[..]);
}

// Hydrate YDoc from ReplicaStore (last_update_b64 or bootstrap).
fn ws_load_ydoc_from_replica(r: const ReplicaStore&, d: ycrdt::YDoc&) -> bool {
    if !restore_document(r,d,false) { return false; }
    if d.items.len == 0 {
        ycrdt::bootstrap_canonical(d, r.ns[..], r.artifact_id[..], r.kind[..], r.content[..]);
    }
    return true;
}

// Persist merged YDoc back into ReplicaStore fields (sv_b64, last_update_b64, content).
fn ws_commit_ydoc_to_replica(d: const ycrdt::YDoc&, r: ReplicaStore&, op_summary: const u8[:]) -> bool {
    if replica_identity(d,r.ns[..],r.artifact_id[..],r.kind[..]).len > 0 { return false; }
    let id = str("ws-", r.sequence + 1);
    if r.mode != MODE_EDIT || find_receipt(r,id[..]) >= 0 { return false; }
    var sv = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(d, sv);
    var empty_sv = yjs::StateVector { .. };
    var full_upd: u8[>..] = [];
    if !ycrdt::ydoc_encode_update_v1(d,empty_sv,full_upd) || full_upd.len > MAX_MESSAGE { return false; }
    if !store_vector(r,sv) { return false; }
    r.last_update_b64.clear();
    yjs::b64_encode(full_upd[..], r.last_update_b64);

    if r.kind[..] == "markdown" {
        let md_root = str(r.ns[..], ".markdown.source");
        var md_txt: u8[>..] = [];
        ycrdt::ydoc_read_text(d, md_root[..], md_txt);
        r.content.clear();
        r.content.append(md_txt[..]);
    }
    record_receipt_and_event(r,"ws-sync",id[..],"ws_sync",op_summary,request_digest("ws_sync",full_upd[..])[..]);
    return true;
}

// Parse ws://host:port[/path] -> (host, port, path, ok)
fn parse_ws_url(url: const u8[:], host_out: u8[>..]&, path_out: u8[>..]&) -> i32, bool {
    host_out.clear();
    path_out.clear();
    if !starts_with(url, "ws://") { return 0, false; }
    let rest = url[5..];
    let slash = find(rest, "/");
    let hostport = if slash >= 0 { rest[..slash] } else { rest };
    if slash >= 0 { path_out.append(rest[slash..]); } else { path_out.append("/collab"); }
    let colon = find(hostport, ":");
    if colon <= 0 { return 0, false; }
    host_out.append(hostport[..colon]);
    let p, okp = parse_int(hostport[colon + 1..]);
    if !okp || p <= 0 || p > 65535 { return 0, false; }
    return p as! i32, true;
}

// Serve a live RFC 6455 WebSocket collaboration endpoint for `store_path` on `host:port`.
// Handles up to `max_sessions` client sync sessions (default 1 when bounded).
// If `port_file` is non-empty, writes the bound numeric port to `port_file` immediately after bind!
// Returns (ok, sessions_synced, bound_port).
fn ws_serve_replica(
    store_path: const u8[:],
    host: const u8[:],
    port: i32,
    auth_token: const u8[:],
    max_sessions: i64,
    port_file: const u8[:]
) -> bool, i64, i32 {
    var rep = ReplicaStore { .. };
    if !load_store(store_path, rep) { return false, 0, 0; }
    var doc = ycrdt::YDoc { .. };
    if rep.mode != MODE_EDIT || !ws_load_ydoc_from_replica(rep, doc) { return false, 0, 0; }

    let listen_fd = net::listen_tcp(host, port);
    if listen_fd <= 0 { return false, 0, 0; }
    defer net::close(listen_fd);
    let bound_port = net::local_port(listen_fd);
    if port_file.len > 0 {
        let ps = str(bound_port);
        if file_exists(port_file) || !os::write_file(port_file, ps[..]) { return false, 0, 0; }
    }

    var synced: i64 = 0;
    let target = if max_sessions <= 0 { 1 } else { max_sessions };
    var attempts: i64 = 0;
    while synced < target && attempts < target * 4 {
        attempts++;
        let cfd = net::accept(listen_fd, 15000);
        if cfd <= 0 { break; }
        let _ = net::set_timeout(cfd, 5000, 5000);

        // 1. Read HTTP/1.1 Upgrade request
        var req: u8[>..] = [];
        if !ws_read_until(cfd, "\r\n\r\n", 16384, req) {
            net::close(cfd);
            continue;
        }
        let hdr_end = find(req[..], "\r\n\r\n");
        let hdrs = req[..hdr_end];

        // 2. Enforce Z3-verified Bearer token authentication gate
        let require_auth = auth_token.len > 0;
        var auth_val: u8[>..] = [];
        var token_ok = false;
        if ws_http_header(hdrs, "authorization", auth_val) {
            let expected = str("Bearer ", auth_token);
            token_ok = auth_val[..] == expected[..];
        }
        if !policy::auth_token_required(require_auth, token_ok) {
            let _ = ws_write_all(cfd, "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            net::close(cfd);
            continue;
        }

        // 3. Compute RFC 6455 Sec-WebSocket-Accept and send 101 Switching Protocols
        var ws_key: u8[>..] = [];
        if !ws_http_header(hdrs, "sec-websocket-key", ws_key) || ws_key.len == 0 {
            let _ = ws_write_all(cfd, "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n");
            net::close(cfd);
            continue;
        }
        var accept: u8[>..] = [];
        ws::accept_key(ws_key[..], accept);
        let resp = str(
            "HTTP/1.1 101 Switching Protocols\r\n",
            "Upgrade: websocket\r\n",
            "Connection: Upgrade\r\n",
            "Sec-WebSocket-Accept: ", accept[..], "\r\n\r\n"
        );
        if !ws_write_all(cfd, resp[..]) {
            net::close(cfd);
            continue;
        }

        // Carry any bytes already read after \r\n\r\n into frame rx buffer
        var rx: u8[>..] = [];
        if hdr_end + 4 < req.len { rx.append(req[hdr_end + 4..]); }

        // 4. Send server SyncStep1 + Awareness
        var srv_sv = yjs::StateVector { .. };
        ycrdt::ydoc_state_vector(doc, srv_sv);
        var s1: u8[>..] = [];
        yjs::encode_sync_step1(srv_sv, s1);
        if !ws_send_binary(cfd, s1[..], false) { net::close(cfd); continue; }

        var aw: u8[>..] = [];
        yjs::encode_awareness(doc.client_id, rep.sequence + 1, "{\"actor\":\"koffice-server\",\"state\":\"live\"}", aw);
        if !ws_send_binary(cfd, aw[..], false) { net::close(cfd); continue; }

        // 5. Process incoming Yjs frames until Close or EOF
        var frame = ws::Frame { .. };
        var session_ok = false;
        var finished = false;
        for _ in 16 {
            if !ws_recv_frame(cfd, rx, frame) { break; }
            if frame.opcode == ws::OP_CLOSE {
                finished = frame.payload.len == 0 || (frame.payload.len >= 2 && frame.payload[0] == 3 && frame.payload[1] == 232);
                break;
            }
            if frame.opcode == ws::OP_PING {
                var pong: u8[>..] = [];
                let zkey: u8[4] = [0; 4];
                ws::encode_frame(ws::OP_PONG, frame.payload[..], true, false, zkey, pong);
                let _ = ws_write_all(cfd, pong[..]);
                continue;
            }
            if frame.opcode == ws::OP_BINARY {
                let mtype, stype, poff, plen, okm = yjs::decode_sync_message(frame.payload[..]);
                if !okm { break; }
                let pay = frame.payload[poff..poff + plen];
                if mtype == yjs::MSG_SYNC && stype == yjs::SYNC_STEP1 {
                    var rem_sv = yjs::StateVector { .. };
                    if yjs::sv_decode(pay, rem_sv) {
                        var delta: u8[>..] = [];
                        if !ycrdt::ydoc_encode_update_v1(doc, rem_sv, delta) { break; }
                        var s2: u8[>..] = [];
                        yjs::encode_sync_step2(delta[..], s2);
                        if !ws_send_binary(cfd, s2[..], false) { break; }
                    } else { break; }
                } else if mtype == yjs::MSG_SYNC && (stype == yjs::SYNC_STEP2 || stype == yjs::SYNC_UPDATE) {
                    if !ycrdt::ydoc_apply_update_v1(doc, pay) { break; }
                    session_ok = true;
                }
            }
        }
        // A partial/invalid frame may already have changed the in-memory YDoc.
        // Drop it and the candidate store on failure. Never serve it to a peer.
        if !finished || !session_ok || !ws_commit_ydoc_to_replica(doc, rep, "ws-server-merged") ||
           !save_store(rep, store_path) {
            net::close(cfd);
            return false, synced, bound_port;
        }
        // A normal closing handshake is sent only after publication.
        let sent = ws_send_close(cfd,false);
        net::close(cfd);
        if !sent { return false, synced, bound_port; }
        synced++;
    }

    return synced == target, synced, bound_port;
}

// Connect local replica `store_path` to a remote RFC 6455 WebSocket collaboration server (`ws://host:port/path`),
// exchange Yjs SyncStep1/SyncStep2/SyncUpdate + Awareness, and persist merged state back to `store_path`.
fn ws_sync_replica(
    store_path: const u8[:],
    url: const u8[:],
    auth_token: const u8[:]
) -> bool, i64, const u8[:] {
    var host: u8[>..] = [];
    var path: u8[>..] = [];
    let port, oku = parse_ws_url(url, host, path);
    if !oku { return false, 0, "office.collaboration.invalid_ws_url"; }

    var rep = ReplicaStore { .. };
    if !load_store(store_path, rep) { return false, 0, "office.collaboration.store_not_found"; }
    var doc = ycrdt::YDoc { .. };
    if rep.mode != MODE_EDIT { return false, 0, "office.collaboration.permission_denied"; }
    if !ws_load_ydoc_from_replica(rep, doc) { return false, 0, "office.collaboration.invalid_store"; }

    let fd = net::connect_tcp(host[..], port, 5000);
    if fd <= 0 { return false, 0, "office.collaboration.ws_connect_failed"; }
    let _ = net::set_timeout(fd, 5000, 5000);

    // 1. Send RFC 6455 HTTP/1.1 Upgrade request with optional Bearer token
    let ws_key = "dGhlIHNhbXBsZSBub25jZQ==";
    var req: u8[>..] = [];
    req.append("GET "); req.append(path[..]); req.append(" HTTP/1.1\r\n");
    req.append("Host: "); req.append(host[..]); req.append("\r\n");
    req.append("Upgrade: websocket\r\nConnection: Upgrade\r\n");
    req.append("Sec-WebSocket-Key: "); req.append(ws_key); req.append("\r\n");
    req.append("Sec-WebSocket-Version: 13\r\n");
    if auth_token.len > 0 {
        req.append("Authorization: Bearer "); req.append(auth_token); req.append("\r\n");
    }
    req.append("\r\n");
    if !ws_write_all(fd, req[..]) {
        net::close(fd);
        return false, 0, "office.collaboration.ws_write_failed";
    }

    // 2. Verify HTTP 101 Switching Protocols + Sec-WebSocket-Accept
    var resp: u8[>..] = [];
    if !ws_read_until(fd, "\r\n\r\n", 16384, resp) {
        net::close(fd);
        return false, 0, "office.collaboration.ws_handshake_failed";
    }
    let hdr_end = find(resp[..], "\r\n\r\n");
    let hdrs = resp[..hdr_end];
    if find(hdrs, " 401 ") >= 0 {
        net::close(fd);
        return false, 0, "office.collaboration.unauthorized";
    }
    if find(hdrs, " 101 ") < 0 {
        net::close(fd);
        return false, 0, "office.collaboration.ws_handshake_rejected";
    }
    var got_acc: u8[>..] = [];
    var exp_acc: u8[>..] = [];
    ws::accept_key(ws_key, exp_acc);
    if !ws_http_header(hdrs, "sec-websocket-accept", got_acc) || got_acc[..] != exp_acc[..] {
        net::close(fd);
        return false, 0, "office.collaboration.ws_accept_mismatch";
    }

    var rx: u8[>..] = [];
    if hdr_end + 4 < resp.len { rx.append(resp[hdr_end + 4..]); }

    // 3. Send client SyncStep1 + full SyncUpdate + Awareness (masked per RFC 6455 client rule!)
    var local_sv = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(doc, local_sv);
    var s1: u8[>..] = [];
    yjs::encode_sync_step1(local_sv, s1);
    if !ws_send_binary(fd, s1[..], true) { net::close(fd); return false,0,"office.collaboration.ws_send_failed"; }

    var empty_sv = yjs::StateVector { .. };
    var local_upd: u8[>..] = [];
    if !ycrdt::ydoc_encode_update_v1(doc,empty_sv,local_upd) || local_upd.len > MAX_MESSAGE {
        net::close(fd);
        return false,0,"office.collaboration.input_too_large";
    }
    var su: u8[>..] = [];
    yjs::encode_sync_update(local_upd[..], su);
    if !ws_send_binary(fd, su[..], true) { net::close(fd); return false,0,"office.collaboration.ws_send_failed"; }

    var aw: u8[>..] = [];
    yjs::encode_awareness(doc.client_id, rep.sequence + 1, "{\"actor\":\"koffice-client\",\"state\":\"syncing\"}", aw);
    if !ws_send_binary(fd, aw[..], true) { net::close(fd); return false,0,"office.collaboration.ws_send_failed"; }

    // 4. Receive server's SyncStep1, Awareness, and SyncStep2 delta, then Close
    var frame = ws::Frame { .. };
    var merged_bytes: i64 = 0;
    var got_step2 = false;
    for _ in 8 {
        if !ws_recv_frame(fd, rx, frame) { break; }
        if frame.opcode == ws::OP_CLOSE { break; }
        if frame.opcode == ws::OP_BINARY {
            let mtype, stype, poff, plen, okm = yjs::decode_sync_message(frame.payload[..]);
            if !okm { break; }
            let pay = frame.payload[poff..poff + plen];
            if mtype == yjs::MSG_SYNC && stype == yjs::SYNC_STEP1 {
                var srv_sv = yjs::StateVector { .. };
                if yjs::sv_decode(pay, srv_sv) {
                    var delta: u8[>..] = [];
                    if !ycrdt::ydoc_encode_update_v1(doc, srv_sv, delta) { break; }
                    var s2: u8[>..] = [];
                    yjs::encode_sync_step2(delta[..], s2);
                    if !ws_send_binary(fd, s2[..], true) { break; }
                } else { break; }
            } else if mtype == yjs::MSG_SYNC && (stype == yjs::SYNC_STEP2 || stype == yjs::SYNC_UPDATE) {
                if !ycrdt::ydoc_apply_update_v1(doc, pay) { break; }
                merged_bytes += plen;
                got_step2 = stype == yjs::SYNC_STEP2;
            }
        }
        if got_step2 { break; }
    }
    let confirmed = got_step2 && ws_send_close(fd, true) && ws_recv_frame(fd,rx,frame) &&
        frame.opcode == ws::OP_CLOSE && frame.payload.len >= 2 && frame.payload[0] == 3 && frame.payload[1] == 232;
    net::close(fd);
    if !confirmed { return false, 0, "office.collaboration.ws_unconfirmed"; }
    if !ws_commit_ydoc_to_replica(doc, rep, "ws-client-merged") || !save_store(rep, store_path) {
        return false, 0, "office.collaboration.save_failed";
    }
    return true, merged_bytes, "";
}
