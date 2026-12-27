// JSON-compatible lib0 Any values used in nested Yjs structures.
namespace yjs;
import std;
import binary;
import json;
import math;
import text.unicode;
import .yjs_v1;

const ANY_MAX_BYTES: i64 = 67108864;
const ANY_MAX_DEPTH: i64 = 64;
const ANY_MAX_VALUES: i64 = 100000;
const ANY_SAFE_INT: i64 = 9007199254740991;

// Keep each object's table live only until its last child. Key bytes belong
// to the wire buffer, so no borrowed slices survive a recursive append.
struct AnyKey {
    start: i64 = -1,
    length: i64 = 0,
}

root struct AnyScope {
    keys: AnyKey[>..] = [],
    remaining: i64 = ANY_MAX_VALUES,
    base: i64 = 0,
}

fn unique_any_key(scope: AnyScope&, base: i64, data: const u8[:], start: i64, length: i64) -> bool {
    let key = data[start..start+length];
    let capacity = scope.keys.len-base;
    var slot = base + (hash(key) % (capacity as u64)) as i64;
    for _ in capacity {
        let entry = scope.keys[slot];
        if entry.start < 0 {
            scope.keys[slot] = AnyKey { start: start, length: length };
            return true;
        }
        if entry.length == length && data[entry.start..entry.start+length] == key { return false; }
        slot++;
        if slot == scope.keys.len { slot = base; }
    }
    return false;
}

fn read_any_int(data: const u8[:], pos: i64&, out: u8[>..]&) -> bool {
    if pos >= data.len { return false; }
    let b: i64 = data[pos];
    pos++;
    var n = b & 63;
    if b >= 128 {
        let high,ok = read_var_uint(data,pos);
        if !ok || high <= 0 || high > (ANY_SAFE_INT >> 6) { return false; }
        n |= high << 6;
    }
    if (b & 64) != 0 {
        if n == 0 { out.append("-0.0"); return true; }
        n = -n;
    }
    format(out,n);
    return true;
}

fn write_any_int(n: i64, out: u8[>..]&) -> bool {
    if n < -ANY_SAFE_INT || n > ANY_SAFE_INT { return false; }
    let mag = abs(n);
    out.push(125);
    var first = mag & 63;
    if n < 0 { first |= 64; }
    if mag >= 64 { first |= 128; }
    out.push(first as u8);
    if mag >= 64 { write_var_uint(out,mag >> 6); }
    return true;
}

fn write_any_number(n: f64, out: u8[>..]&) -> bool {
    if !is_finite(n) { return false; }
    if n == 0.0 && binary::bits_of_f64(n) != 0 {
        out.push(125);
        out.push(64);
        return true;
    }
    if abs(n) <= ANY_SAFE_INT {
        let integer = n as i64;
        if integer == n { return write_any_int(integer,out); }
    }
    if abs(n) <= 3.4028234663852886e38 && (n as f32) == n {
        out.push(124);
        binary::write_f32be(out,n as f32);
    } else {
        out.push(123);
        binary::write_f64be(out,n);
    }
    return true;
}

// A control byte expands to as many as six bytes in JSON. Check the
// escaped size before allocating when the worst case reaches the limit.
fn any_string_fits(s: const u8[:], available: i64) -> bool {
    if s.len > available || !unicode::valid_utf8(s) { return false; }
    if s.len <= available/6 { return true; }
    var size = s.len;
    for ch in s {
        if ch == '"' || ch == '\\' || ch == 8 || ch == 9 || ch == 10 || ch == 12 || ch == 13 { size++; }
        else if ch < 32 { size += 5; }
        if size > available { return false; }
    }
    return true;
}

recursive fn read_any_value(data: const u8[:], pos: i64&, out: u8[>..]&, scope: AnyScope&, depth: i64) -> bool {
    if pos >= data.len || depth > ANY_MAX_DEPTH || scope.remaining < 1 || out.len-scope.base >= ANY_MAX_BYTES { return false; }
    scope.remaining--;
    let tag = data[pos];
    pos++;
    if tag == 126 { out.append("null"); }
    else if tag == 120 || tag == 121 { json::format_bool(out,tag == 120); }
    else if tag == 125 { return read_any_int(data,pos,out); }
    else if tag == 124 || tag == 123 {
        var n = 0.0;
        if tag == 124 {
            let small,ok = binary::read_f32be(data,pos);
            if !ok { return false; }
            n = small;
            pos += 4;
        } else {
            let full,ok = binary::read_f64be(data,pos);
            if !ok { return false; }
            n = full;
            pos += 8;
        }
        if !is_finite(n) { return false; }
        json::format_number(out,n);
    } else if tag == 119 {
        let at,len,ok = read_var_bytes_range(data,pos);
        if !ok || !any_string_fits(data[at..at+len],ANY_MAX_BYTES-(out.len-scope.base)-2) { return false; }
        json::format_string(out,data[at..at+len]);
    } else if tag == 117 || tag == 118 {
        let count,ok = read_var_uint(data,pos);
        if !ok || count < 0 || count > scope.remaining || count > data.len-pos { return false; }
        let object = tag == 118;
        let base = scope.keys.len;
        if object { scope.keys.resize(base+count*2+1,AnyKey { .. }); }
        out.push(if object { '{' } else { '[' });
        for i in count {
            if i != 0 { out.push(','); }
            if object {
                let at,len,key_ok = read_var_bytes_range(data,pos);
                if !key_ok || !any_string_fits(data[at..at+len],ANY_MAX_BYTES-(out.len-scope.base)-3) ||
                    !unique_any_key(scope,base,data,at,len) { return false; }
                json::format_key(out,data[at..at+len]);
            }
            if !read_any_value(data,pos,out,scope,depth+1) { return false; }
        }
        out.push(if object { '}' } else { ']' });
        if object { scope.keys.resize(base,AnyKey { .. }); }
    } else { return false; }
    return true;
}

recursive fn write_any_value(value: json::Node?, out: u8[>..]&, scope: AnyScope&, depth: i64) -> bool {
    guard value else { return false; }
    if depth > ANY_MAX_DEPTH || scope.remaining < 1 || out.len-scope.base >= ANY_MAX_BYTES { return false; }
    scope.remaining--;
    var object = false;
    var count = 0;
    match value.val {
        Null => { out.push(126); return true; },
        Bool b => { out.push(if b.v { 120 } else { 121 }); return true; },
        Int n => { return write_any_int(n.v,out); },
        Num n => { return write_any_number(n.v,out); },
        Str s => {
            if s.s.len > ANY_MAX_BYTES-(out.len-scope.base) || !unicode::valid_utf8(s.s) { return false; }
            out.push(119);
            write_var_string(out,s.s);
            return true;
        },
        Arr a => { count = a.count; },
        Obj m => { count = m.count; object = true; },
    }
    if count < 0 || count > scope.remaining { return false; }
    out.push(if object { 118 } else { 117 });
    write_var_uint(out,count);
    let base = scope.keys.len;
    if object { scope.keys.resize(base+count*2+1,AnyKey { .. }); }
    var child = value.first;
    while child {
        if count == 0 { return false; }
        if object {
            let len = child.key.len;
            if len > ANY_MAX_BYTES-(out.len-scope.base) || !unicode::valid_utf8(child.key) { return false; }
            write_var_string(out,child.key);
            if !unique_any_key(scope,base,out[..],out.len-len,len) { return false; }
        }
        if !write_any_value(child,out,scope,depth+1) { return false; }
        count--;
        child .= child.next;
    }
    if object { scope.keys.resize(base,AnyKey { .. }); }
    return count == 0;
}

fn read_any(data: const u8[:], pos: i64&, out: u8[>..]&) -> bool {
    if pos < 0 || pos >= data.len { return false; }
    var scope = AnyScope { base: out.len, .. };
    var cursor = 0;
    let size = min(ANY_MAX_BYTES,data.len-pos);
    if !read_any_value(data[pos..pos+size],cursor,out,scope,0) || out.len-scope.base > ANY_MAX_BYTES {
        out.resize(scope.base,0);
        return false;
    }
    pos += cursor;
    return true;
}

fn write_any(value: json::Node?, out: u8[>..]&) -> bool {
    var scope = AnyScope { base: out.len, .. };
    if !write_any_value(value,out,scope,0) || out.len-scope.base > ANY_MAX_BYTES {
        out.resize(scope.base,0);
        return false;
    }
    return true;
}
