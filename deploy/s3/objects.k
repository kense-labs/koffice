// Local integration profile for a versioned S3 bucket. The host signs one
// exact URL at a time. No client credentials or endpoint discovery.
namespace ko_objects;
import std;
import crypto;
import hex;
import base64;
import http.client;

const MAX_BYTES: i64 = 20971520;
const OK: i64 = 0;
const BAD_TARGET: i64 = -1;
const MISMATCH: i64 = -2;
const EXISTS: i64 = -3;
const DENIED: i64 = -4;
const UNKNOWN: i64 = -5;
const UNAVAILABLE: i64 = -6;

fn token(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 128 || s[0] == '.' { return false; }
    for c in s {
        if (c < 'a' || c > 'z') && (c < 'A' || c > 'Z') && (c < '0' || c > '9') &&
           c != '-' && c != '_' && c != '.' { return false; }
    }
    return true;
}

fn digest(s: const u8[:]) -> bool {
    if s.len != 64 { return false; }
    for c in s {
        if (c < '0' || c > '9') && (c < 'a' || c > 'f') { return false; }
    }
    return true;
}

fn valid_url(url: const u8[:], port: i64, bucket: const u8[:], tenant: const u8[:], doc: const u8[:],
             sha: const u8[:], version: const u8[:]) -> bool {
    if port < 1 || port > 65535 || url.len > 2048 || !token(bucket) || !token(tenant) ||
       !token(doc) || !digest(sha) || (version.len > 0 && (!token(version) || version == "null")) { return false; }
    let prefix = str("http://127.0.0.1:",port,"/",bucket,"/",tenant,"/",doc,"/",sha,"?");
    if !starts_with(url,prefix[..]) { return false; }
    var query = url[prefix.len..];
    var mask: i64 = 0;
    let headers = if version.len > 0 { "host" } else { "host%3Bif-none-match%3Bx-amz-checksum-sha256" };
    for c in query { if c <= 32 || c >= 127 || c == '#' || c == '\\' { return false; } }
    while query.len > 0 {
        let pos = find(query,"&");
        let item = if pos < 0 { query } else { query[..pos] };
        let sep = find(item,"=");
        if sep < 1 || sep == item.len-1 { return false; }
        let name = item[..sep];
        let val = item[sep+1..];
        var flag: i64 = 0;
        if name == "X-Amz-Algorithm" && val == "AWS4-HMAC-SHA256" { flag = 1; }
        else if name == "X-Amz-Credential" { flag = 2; }
        else if name == "X-Amz-Date" && val.len == 16 { flag = 4; }
        else if name == "X-Amz-Expires" {
            let seconds, ok = parse_int(val);
            if ok && seconds > 0 && seconds <= 300 { flag = 8; }
        }
        else if name == "X-Amz-SignedHeaders" && val == headers { flag = 16; }
        else if name == "X-Amz-Signature" && digest(val) { flag = 32; }
        else if name == "versionId" && val == version { flag = 64; }
        if flag == 0 || (flag & mask) != 0 { return false; }
        mask = mask | flag;
        if pos < 0 { break; }
        if pos == query.len - 1 { return false; }
        query = query[pos+1..];
    }
    return mask == (if version.len > 0 { 127 } else { 63 });
}

fn checksum(data: const u8[:], expected: const u8[:], b64: u8[>..]&) -> bool {
    var hash = crypto::sha256_init();
    crypto::sha256_update(hash,data);
    let bytes = crypto::sha256_final(hash);
    var actual: u8[>..] = [];
    hex::encode(actual,bytes[..]);
    if actual[..] != expected { return false; }
    base64::encode(b64,bytes[..]);
    return true;
}

fn read_version(headers: const u8[:], version: u8[>..]&) -> bool {
    var pos: i64 = 0;
    while pos < headers.len {
        var end = pos;
        while end < headers.len && headers[end] != '\n' { end++; }
        let line = headers[pos..end];
        let sep = find(line,":");
        if sep > 0 && http::eq_ci(line[..sep],"x-amz-version-id") {
            let value = trim(line[sep+1..]);
            if version.len != 0 || !token(value) || value == "null" { return false; }
            version.append(value);
        }
        pos = end+1;
    }
    return version.len > 0;
}

// A timeout or missing version after transmission is inconclusive. The host
// must reconcile with the bucket before registering any version as durable.
fn upload(port: i64, bucket: const u8[:], tenant: const u8[:], doc: const u8[:],
          url: const u8[:], sha: const u8[:], data: const u8[:], version: u8[>..]&) -> i64 {
    version.clear();
    if data.len == 0 || data.len > MAX_BYTES || !valid_url(url,port,bucket,tenant,doc,sha,"") { return BAD_TARGET; }
    var b64: u8[>..] = [];
    if !checksum(data,sha,b64) { return MISMATCH; }
    var req = http::Request { method:"PUT", allow_private:true, follow_redirects:false,
                              use_env_proxy:false, max_response_bytes:65536, .. };
    req.url.append(url);
    req.headers.append("If-None-Match: *\r\nx-amz-checksum-sha256: ");
    req.headers.append(b64[..]);
    req.headers.append("\r\n");
    req.body.append(data);
    var resp = http::Response { .. };
    var err: u8[>..] = [];
    if !http::request(req,resp,err) { return UNKNOWN; }
    if resp.status == 412 { return EXISTS; }
    if resp.status >= 400 && resp.status < 500 { return DENIED; }
    var id: u8[>..] = [];
    if resp.status != 200 || !read_version(resp.headers_raw[..],id) { return UNKNOWN; }
    version.append(id[..]);
    return OK;
}

fn download(port: i64, bucket: const u8[:], tenant: const u8[:], doc: const u8[:],
            url: const u8[:], sha: const u8[:], version: const u8[:], size: i64, data: u8[>..]&) -> i64 {
    data.clear();
    if version.len == 0 || size < 1 || size > MAX_BYTES ||
        !valid_url(url,port,bucket,tenant,doc,sha,version) { return BAD_TARGET; }
    var req = http::Request { allow_private:true, follow_redirects:false, use_env_proxy:false,
                              max_response_bytes:MAX_BYTES, .. };
    req.url.append(url);
    var resp = http::Response { .. };
    var err: u8[>..] = [];
    if !http::request(req,resp,err) { return UNAVAILABLE; }
    if resp.status != 200 { return DENIED; }
    var id: u8[>..] = [];
    var b64: u8[>..] = [];
    if !read_version(resp.headers_raw[..],id) || version != id[..] ||
       resp.body.len != size || !checksum(resp.body[..],sha,b64) { return MISMATCH; }
    data.append(resp.body[..]);
    return OK;
}
