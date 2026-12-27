// Explicit TLS endpoint for distributed rooms. Only the fixed loopback
// endpoint can use the legacy unencrypted wire format.
namespace room_transport;
import std;
import os;
import net;
import tls;
import time;
import crypto;

const SOURCE_LIMIT: i64 = 67108864;

struct Endpoint {
    host: u8[..253] = "",
    authority: u8[..4096] = "",
}

root struct Identity {
    cert: u8[>..] = [],
    key: u8[>..] = [],
}

fn valid_host(host: const u8[:]) -> bool {
    if host.len == 0 || host.len > 253 { return false; }
    var ip: u8[4] = [0;4];
    if tls::parse_ipv4_literal(host,ip[..]) { return host != "0.0.0.0"; }
    var alpha = false;
    var label = 0;
    for b, i in host {
        if b == '.' {
            if label == 0 || host[i-1] == '-' { return false; }
            label = 0;
            continue;
        }
        if (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') { alpha = true; }
        else if !(b >= '0' && b <= '9') && (b != '-' || label == 0) { return false; }
        label++;
        if label > 63 { return false; }
    }
    return label > 0 && alpha && host[host.len-1] != '-';
}

// Issue a new room authority and a single DNS or IPv4 identity. Never
// persist the signing key. The only file clients need is ca.der.
fn provision(dir: const u8[:], host: const u8[:]) -> bool {
    if dir.len == 0 || !valid_host(host) || file_exists(dir) { return false; }
    var issuer: u8[121] = [0;121];
    var server: u8[121] = [0;121];
    defer secure_zero(issuer[..]);
    defer secure_zero(server[..]);
    if !crypto::p256_keygen_sec1(issuer[..]) || !crypto::p256_keygen_sec1(server[..]) { return false; }
    let now = time::now_unix();
    let org = "KOffice";
    let ca_name = "KOffice Room CA";
    var ca: u8[>..] = [];
    var cert: u8[>..] = [];
    var ip: u8[4] = [0;4];
    let numeric = tls::parse_ipv4_literal(host,ip[..]);
    if !tls::x509_create_cert_p256(ca_name,org,ca_name,org,issuer[56..],issuer[..],true,
                                  now-300,now+31536000,ca) ||
       !tls::x509_create_cert_p256_san(host,org,ca_name,org,server[56..],issuer[..],false,
                                  now-300,now+31536000,if numeric { "" } else { host },
                                  if numeric { host } else { "" },cert) { return false; }
    if !os_detail::make_dir_exclusive(dir) { return false; }
    let key_file = str(dir,"/server.key");
    if !chmod(dir,448) || !write_file_atomic(key_file[..],server[..]) || !chmod(key_file[..],384) ||
        !write_file_atomic(str(dir,"/server.der")[..],cert[..]) ||
        !write_file_atomic(str(dir,"/ca.der")[..],ca[..]) {
        let _ = os::remove_dir_all(dir);
        return false;
    }
    return true;
}

fn configure(endpoint: Endpoint&, host: const u8[:], ca_file: const u8[:]) -> bool {
    if !valid_host(host) || ca_file.len == 0 || stat_size(ca_file,true) > 4096 { return false; }
    var data: u8[>..] = [];
    if !read_file(ca_file,data) || data.len < 64 || data.len > 4096 { return false; }
    endpoint.host.clear();
    endpoint.host.append(host);
    endpoint.authority.clear();
    endpoint.authority.append(data[..]);
    return true;
}

fn load(id: Identity&, dir: const u8[:]) -> bool {
    let key_file = str(dir,"/server.key");
    let cert_file = str(dir,"/server.der");
    let ca_file = str(dir,"/ca.der");
    if stat_kind(dir,false) != 2 || stat_kind(key_file[..],false) != 1 ||
        (stat_mode(dir,false) & 63) != 0 || (stat_mode(key_file[..],false) & 63) != 0 { return false; }
    if stat_size(key_file[..],true) != 121 || stat_size(cert_file[..],true) > 4096 ||
        stat_size(ca_file[..],true) > 4096 { return false; }
    var ca: u8[>..] = [];
    var pub: u8[>..] = [];
    var cn: u8[>..] = [];
    var org: u8[>..] = [];
    var derived: u8[65] = [0;65];
    return read_file(cert_file[..],id.cert) && read_file(key_file[..],id.key) && id.key.len == 121 &&
        read_file(ca_file[..],ca) && tls::x509_verify_signed_by_ca(id.cert[..],ca[..],pub,cn,org) &&
        crypto::p256_public_from_secret(id.key[7..39],derived[..]) && derived[..] == pub[..] && pub[..] == id.key[56..];
}

fn handshake(fd: i64, id: const Identity&, ch: tls::Channel&) -> bool {
    var cert: u8[>..] = [];
    var key: u8[>..] = [];
    cert.append(id.cert[..]);
    key.append(id.key[..]);
    defer secure_zero(key[..]);
    var cn: u8[>..] = [];
    var org: u8[>..] = [];
    var session = tls::Channel { .. };
    var ok = false;
    task_scope(tls::server_handshake_async(fd,cert[..],key[..],"",session,cn,org,5000)) { scope =>
        ok = scope.join(0);
    }
    if ok { ch = session; }
    tls::reset(session);
    return ok;
}

fn send(fd: i64, ch: tls::Channel&, payload: const u8[:]) -> bool {
    let prefix = str(payload.len,"\n");
    return tls::send(fd,ch,prefix[..]) && tls::send(fd,ch,payload);
}

// TLS records do not delimit application messages. Enforce the length
// before growing the buffer and permit splits anywhere in the prefix.
fn receive(fd: i64, ch: tls::Channel&, limit: i64, out: u8[>..]&) -> bool {
    out.clear();
    let start = clock_ns();
    var chunk: u8[>..] = [];
    var size = 0;
    var digits = 0;
    var body = false;
    loop {
        chunk.clear();
        if clock_ns()-start > 15000000000 || !tls::receive(fd,ch,chunk) || ch.eof || chunk.len == 0 { return false; }
        var pos = 0;
        while !body && pos < chunk.len {
            let b = chunk[pos];
            pos++;
            if b == '\n' {
                if size == 0 { return false; }
                body = true;
            } else {
                if b < '0' || b > '9' || digits >= 9 { return false; }
                size = size*10 + b-'0';
                if size > limit { return false; }
                digits++;
            }
        }
        if body {
            if chunk.len - pos > size - out.len { return false; }
            out.append(chunk[pos..]);
            if out.len == size { return true; }
        }
    }
}

fn exchange(endpoint: const Endpoint&, port: i32, request: const u8[:], limit: i64, out: u8[>..]&) -> bool {
    if endpoint.host.len == 0 || endpoint.authority.len == 0 || port < 1 { return false; }
    let fd = net::connect_tcp(endpoint.host[..],port,3000);
    if fd <= 0 { return false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd,5000,5000);
    var ch = tls::Channel { .. };
    defer tls::reset(ch);
    if !tls::client_handshake(fd,endpoint.host[..],endpoint.authority[..],ch) { return false; }
    return send(fd,ch,request) && receive(fd,ch,limit,out);
}
