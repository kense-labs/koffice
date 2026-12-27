// Pure K Native Yjs v1 Binary Wire Codec (lib0 varUint/varBytes/varString/Any,
// StateVector, UpdateV1, Sync Step1/Step2/Update, Awareness, Base64).
// Wire-compatible with Browser Yjs and Rust Yrs (`aster-office collab`).
namespace yjs;
import std;

const MAX_VECTOR_CLIENTS: i64 = 4096;
const MAX_CLIENT_STRUCTS: i64 = 100000;
const MAX_CLIENT_ID: i64 = 9007199254740991;
const MSG_SYNC: i64 = 0;
const MSG_AWARENESS: i64 = 1;

const SYNC_STEP1: i64 = 0;
const SYNC_STEP2: i64 = 1;
const SYNC_UPDATE: i64 = 2;

const TAG_GC: i64 = 0;
const TAG_DELETED: i64 = 1;
const TAG_JSON: i64 = 2;
const TAG_BINARY: i64 = 3;
const TAG_STRING: i64 = 4;
const TAG_EMBED: i64 = 5;
const TAG_FORMAT: i64 = 6;
const TAG_TYPE: i64 = 7;
const TAG_ANY: i64 = 8;
const TAG_DOC: i64 = 9;

const TYPE_ARRAY: i64 = 0;
const TYPE_MAP: i64 = 1;
const TYPE_TEXT: i64 = 2;

const B64_ALPHABET: const u8[:] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// Standard RFC 4648 Base64 encode & decode
fn b64_encode(data: const u8[:], out: u8[>..]&) {
    out.clear();
    var i = 0;
    while i < data.len {
        let b0: i64 = data[i];
        let has1 = i + 1 < data.len;
        let has2 = i + 2 < data.len;
        let b1: i64 = if has1 { data[i + 1] } else { 0 };
        let b2: i64 = if has2 { data[i + 2] } else { 0 };
        let n: i64 = (b0 << 16) | (b1 << 8) | b2;
        out.push(B64_ALPHABET[(n >> 18) & 63]);
        out.push(B64_ALPHABET[(n >> 12) & 63]);
        out.push(if has1 { B64_ALPHABET[(n >> 6) & 63] } else { '=' });
        out.push(if has2 { B64_ALPHABET[n & 63] } else { '=' });
        i += 3;
    }
}

fn b64_val(ch: u8) -> i64 {
    if ch >= 'A' && ch <= 'Z' { return ch - 'A'; }
    if ch >= 'a' && ch <= 'z' { return ch - 'a' + 26; }
    if ch >= '0' && ch <= '9' { return ch - '0' + 52; }
    if ch == '+' { return 62; }
    if ch == '/' { return 63; }
    return -1;
}

fn b64_decode(src: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let s = trim(src);
    if s.len == 0 { return true; }
    if s.len % 4 != 0 { return false; }
    var i = 0;
    while i < s.len {
        let v0 = b64_val(s[i]);
        let v1 = b64_val(s[i + 1]);
        if v0 < 0 || v1 < 0 { return false; }
        let p2 = s[i + 2] == '=';
        let p3 = s[i + 3] == '=';
        let v2 = if p2 { 0 } else { b64_val(s[i + 2]) };
        let v3 = if p3 { 0 } else { b64_val(s[i + 3]) };
        if (!p2 && v2 < 0) || (!p3 && v3 < 0) { return false; }
        let n = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3;
        out.push(((n >> 16) & 255) as! u8);
        if !p2 { out.push(((n >> 8) & 255) as! u8); }
        if !p3 { out.push((n & 255) as! u8); }
        i += 4;
    }
    return true;
}

// lib0 unsigned varint (LEB128) encode & decode
fn write_var_uint(out: u8[>..]&, val_in: i64) {
    var v = val_in;
    if v < 0 { v = 0; }
    while v > 127 {
        out.push(((v & 127) | 128) as! u8);
        v = v >> 7;
    }
    out.push((v & 127) as! u8);
}

fn read_var_uint(data: const u8[:], pos: i64&) -> i64, bool {
    var res: i64 = 0;
    var shift: i64 = 0;
    while pos < data.len && shift < 63 {
        let b: i64 = data[pos];
        pos++;
        res = res | ((b & 127) << shift);
        if (b & 128) == 0 { return res, true; }
        shift += 7;
    }
    return 0, false;
}

fn write_var_bytes(out: u8[>..]&, payload: const u8[:]) {
    write_var_uint(out, payload.len);
    out.append(payload);
}

fn write_var_string(out: u8[>..]&, s: const u8[:]) {
    write_var_uint(out, s.len);
    out.append(s);
}

fn read_var_bytes_range(data: const u8[:], pos: i64&) -> i64, i64, bool {
    let n, ok = read_var_uint(data, pos);
    if !ok || n < 0 || n > data.len - pos { return 0, 0, false; }
    let start = pos;
    pos += n;
    return start, n, true;
}

// Yjs v1 StateVector: map<client_id, clock>
struct ClockEntry {
    client_id: i64 = 0,
    clock: i64 = 0,
}

root struct StateVector {
    entries: ClockEntry[>..] = [],
}

fn sv_get(sv: const StateVector&, client_id: i64) -> i64 {
    for e in sv.entries {
        if e.client_id == client_id { return e.clock; }
    }
    return 0;
}

fn sv_set(sv: StateVector&, client_id: i64, clock: i64) {
    if clock <= 0 { return; }
    for i in sv.entries.len {
        if sv.entries[i].client_id == client_id {
            if clock > sv.entries[i].clock {
                var e = sv.entries[i];
                e.clock = clock;
                sv.entries[i] = e;
            }
            return;
        }
    }
    // Locally constructed vectors use Aster's ascending client-id order.
    // Otherwise the same clocks produce different digests after a merge.
    var pos = sv.entries.len;
    let added = ClockEntry { client_id:client_id,clock:clock };
    sv.entries.push(added);
    while pos > 0 && sv.entries[pos-1].client_id > client_id {
        sv.entries[pos] = sv.entries[pos-1];
        pos--;
    }
    sv.entries[pos] = added;
}

fn sv_encode(sv: const StateVector&, out: u8[>..]&) {
    out.clear();
    write_var_uint(out, sv.entries.len);
    for e in sv.entries {
        write_var_uint(out, e.client_id);
        write_var_uint(out, e.clock);
    }
}

fn sv_decode(data: const u8[:], sv: StateVector&, strict: bool = false) -> bool {
    sv.entries.clear();
    var pos = 0;
    let cnt, ok = read_var_uint(data, pos);
    if !ok || cnt < 0 || cnt > MAX_VECTOR_CLIENTS { return false; }
    for _ in cnt {
        let cid, ok1 = read_var_uint(data, pos);
        let clk, ok2 = read_var_uint(data, pos);
        if !ok1 || !ok2 { return false; }
        if strict {
            // Input preconditions must not lose zero entries or merge a
            // duplicate client with a stale clock into a matching guard.
            if cid > MAX_CLIENT_ID || clk > 4294967295 { return false; }
            for e in sv.entries { if e.client_id == cid { return false; } }
            sv.entries.push(ClockEntry { client_id: cid, clock: clk });
        } else { sv_set(sv, cid, clk); }
    }
    return pos == data.len;
}

fn sv_to_base64(sv: const StateVector&, out: u8[>..]&) {
    var raw: u8[>..] = [];
    sv_encode(sv, raw);
    b64_encode(raw[..], out);
}

// Encode empty Yjs v1 UpdateV1: [0x00, 0x00] -> Base64 "AAA="
fn encode_empty_update_v1(out: u8[>..]&) {
    out.clear();
    out.push(0);
    out.push(0);
}

// Encode a standard Yjs v1 UpdateV1 inserting `text` into a named root YText (e.g. "content")
// at (client_id, clock). Directly decodable by Rust Yrs (`yrs::Update::decode_v1`) and Browser Yjs!
fn encode_ytext_insert_v1(client_id: i64, clock: i64, root_name: const u8[:], text: const u8[:], out: u8[>..]&) {
    out.clear();
    if text.len == 0 {
        encode_empty_update_v1(out);
        return;
    }
    write_var_uint(out, 1);          // 1 client block
    write_var_uint(out, 1);          // 1 item struct
    write_var_uint(out, client_id);
    write_var_uint(out, clock);
    // Item header: info = TAG_STRING (4), no origin (0x80=0), no rightOrigin (0x20=0), no parentSub (0x40=0)
    out.push(TAG_STRING as! u8);
    out.push(1);                     // parentInfo = 1 (named root parent string)
    write_var_string(out, root_name);
    write_var_string(out, text);
    // DeleteSet: 0 clients
    write_var_uint(out, 0);
}

// Encode a standard Yjs v1 UpdateV1 setting key->string value on a named root YMap
// at (client_id, clock). Directly decodable by Rust Yrs & Browser Yjs!
fn encode_ymap_set_str_v1(client_id: i64, clock: i64, root_name: const u8[:], key: const u8[:], val: const u8[:], out: u8[>..]&) {
    out.clear();
    write_var_uint(out, 1);          // 1 client block
    write_var_uint(out, 1);          // 1 item struct
    write_var_uint(out, client_id);
    write_var_uint(out, clock);
    // Item header: TAG_ANY (8) | BIT6 HAS_PARENT_SUB (0x20) = 0x28
    out.push((TAG_ANY | 0x20) as! u8);
    out.push(1);                     // parentInfo = 1 (named root parent string)
    write_var_string(out, root_name);
    write_var_string(out, key);      // parentSub = map key
    // Content Any: 1 item, lib0 Any::String tag = 119
    write_var_uint(out, 1);
    out.push(119);
    write_var_string(out, val);
    // DeleteSet: 0 clients
    write_var_uint(out, 0);
}

// Decode & validate a Yjs v1 UpdateV1 binary payload, updating StateVector and extracting
// any inserted string text payload. Returns ok=true iff wire format is valid Yjs v1.
fn apply_update_v1(data: const u8[:], sv: StateVector&, extracted_text: u8[>..]&) -> bool {
    if data.len < 2 { return false; }
    var pos = 0;
    let num_clients, ok_nc = read_var_uint(data, pos);
    if !ok_nc || num_clients < 0 || num_clients > MAX_VECTOR_CLIENTS { return false; }

    for _ in num_clients {
        let num_structs, ok_ns = read_var_uint(data, pos);
        let client_id, ok_cid = read_var_uint(data, pos);
        var clock, ok_clk = read_var_uint(data, pos);
        if !ok_ns || !ok_cid || !ok_clk || num_structs < 0 || num_structs > 100000 { return false; }

        for _ in num_structs {
            if pos >= data.len { return false; }
            let info = data[pos];
            pos++;
            let tag = info & 31;
            if tag == 0 {
                // GC struct
                let glen, ok_g = read_var_uint(data, pos);
                if !ok_g { return false; }
                clock += glen;
                continue;
            }
            if tag == 10 {
                // Skip struct
                let slen, ok_s = read_var_uint(data, pos);
                if !ok_s { return false; }
                clock += slen;
                continue;
            }
            let has_origin = (info & 0x80) != 0;
            let has_right = (info & 0x40) != 0;
            let has_sub = (info & 0x20) != 0;
            if has_origin {
                let _, ok1 = read_var_uint(data, pos);
                let _, ok2 = read_var_uint(data, pos);
                if !ok1 || !ok2 { return false; }
            }
            if has_right {
                let _, ok1 = read_var_uint(data, pos);
                let _, ok2 = read_var_uint(data, pos);
                if !ok1 || !ok2 { return false; }
            }
            if !has_origin && !has_right {
                if pos >= data.len { return false; }
                let pinfo = data[pos];
                pos++;
                if pinfo == 1 {
                    let _, _, ok_p = read_var_bytes_range(data, pos);
                    if !ok_p { return false; }
                } else {
                    let _, ok1 = read_var_uint(data, pos);
                    let _, ok2 = read_var_uint(data, pos);
                    if !ok1 || !ok2 { return false; }
                }
            }
            if has_sub {
                let _, _, ok_sub = read_var_bytes_range(data, pos);
                if !ok_sub { return false; }
            }

            // Read item content by tag
            if tag == TAG_DELETED {
                let dlen, ok_d = read_var_uint(data, pos);
                if !ok_d { return false; }
                clock += dlen;
            } else if tag == TAG_STRING {
                let off, len, ok_s = read_var_bytes_range(data, pos);
                if !ok_s { return false; }
                let s = data[off..off + len];
                extracted_text.append(s);
                // Yjs clock advances by UTF-16 code units (for ASCII == len)
                var u16_units = 0;
                each_utf8(s) { cp => u16_units += if cp >= 0x10000 { 2 } else { 1 }; }
                clock += max(1, u16_units);
            } else if tag == TAG_BINARY {
                let _, _, ok_b = read_var_bytes_range(data, pos);
                if !ok_b { return false; }
                clock += 1;
            } else if tag == TAG_JSON {
                let cnt, ok_c = read_var_uint(data, pos);
                if !ok_c { return false; }
                for _ in cnt {
                    let _, _, ok_j = read_var_bytes_range(data, pos);
                    if !ok_j { return false; }
                }
                clock += max(1, cnt);
            } else if tag == TAG_TYPE {
                let _, ok_t = read_var_uint(data, pos);
                if !ok_t { return false; }
                clock += 1;
            } else if tag == TAG_ANY {
                let cnt, ok_c = read_var_uint(data, pos);
                if !ok_c || cnt < 0 || cnt > 1024 { return false; }
                for _ in cnt {
                    if pos >= data.len { return false; }
                    let atag = data[pos];
                    pos++;
                    if atag == 119 {
                        let off, len, ok_s = read_var_bytes_range(data, pos);
                        if !ok_s { return false; }
                        extracted_text.append(data[off..off + len]);
                    } else if atag == 125 {
                        let _, ok_n = read_var_uint(data, pos);
                        if !ok_n { return false; }
                    } else if atag == 120 || atag == 121 || atag == 126 || atag == 127 {
                        // true / false / null / undefined: 0 extra bytes
                    } else {
                        return false;
                    }
                }
                clock += max(1, cnt);
            } else {
                return false;
            }
        }
        sv_set(sv, client_id, clock);
    }

    // Parse DeleteSet
    if pos < data.len {
        let dclients, ok_dc = read_var_uint(data, pos);
        if !ok_dc || dclients < 0 || dclients > MAX_VECTOR_CLIENTS { return false; }
        for _ in dclients {
            let _, ok1 = read_var_uint(data, pos);
            let nr, ok2 = read_var_uint(data, pos);
            if !ok1 || !ok2 { return false; }
            for _ in nr {
                let _, ok_c = read_var_uint(data, pos);
                let _, ok_l = read_var_uint(data, pos);
                if !ok_c || !ok_l { return false; }
            }
        }
    }
    return pos == data.len;
}

// Yjs Sync Protocol Message Framers (exact byte parity with y-protocols/sync & Rust yrs):
// SyncStep1 = [0, 0, varBytes(sv)]
fn encode_sync_step1(sv: const StateVector&, out: u8[>..]&) {
    out.clear();
    var sv_raw: u8[>..] = [];
    sv_encode(sv, sv_raw);
    write_var_uint(out, MSG_SYNC);
    write_var_uint(out, SYNC_STEP1);
    write_var_bytes(out, sv_raw[..]);
}

// SyncStep2 = [0, 1, varBytes(update)]
fn encode_sync_step2(update_v1: const u8[:], out: u8[>..]&) {
    out.clear();
    write_var_uint(out, MSG_SYNC);
    write_var_uint(out, SYNC_STEP2);
    write_var_bytes(out, update_v1);
}

// SyncUpdate = [0, 2, varBytes(update)]
fn encode_sync_update(update_v1: const u8[:], out: u8[>..]&) {
    out.clear();
    write_var_uint(out, MSG_SYNC);
    write_var_uint(out, SYNC_UPDATE);
    write_var_bytes(out, update_v1);
}

// Awareness Update = [1, varBytes([1, clientId, clock, varString(json)])]
fn encode_awareness(client_id: i64, clock: i64, state_json: const u8[:], out: u8[>..]&) {
    out.clear();
    var inner: u8[>..] = [];
    write_var_uint(inner, 1);
    write_var_uint(inner, client_id);
    write_var_uint(inner, clock);
    write_var_string(inner, state_json);
    write_var_uint(out, MSG_AWARENESS);
    write_var_bytes(out, inner[..]);
}

// Decode outer sync/awareness message frame -> (msg_type, sub_type, payload_off, payload_len, ok)
fn decode_sync_message(msg: const u8[:]) -> i64, i64, i64, i64, bool {
    var pos = 0;
    let mtype, ok1 = read_var_uint(msg, pos);
    if !ok1 { return 0, 0, 0, 0, false; }
    if mtype == MSG_SYNC {
        let stype, ok2 = read_var_uint(msg, pos);
        if !ok2 { return 0, 0, 0, 0, false; }
        let off, len, ok3 = read_var_bytes_range(msg, pos);
        if !ok3 { return 0, 0, 0, 0, false; }
        return mtype, stype, off, len, true;
    }
    if mtype == MSG_AWARENESS {
        let off, len, ok2 = read_var_bytes_range(msg, pos);
        if !ok2 { return 0, 0, 0, 0, false; }
        return mtype, 0, off, len, true;
    }
    return 0, 0, 0, 0, false;
}
