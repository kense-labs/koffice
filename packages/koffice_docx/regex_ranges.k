// Translate scalar intervals to UTF-8 byte sequences, never one alternative
// per character. All offsets and captures stay in the original encoded text.
namespace regex_scalar;
import std;
import text.unicode;
import .regex_classes;

struct Interval {
    lo: i64,
    hi: i64,
}

fn hex_scalar(src: const u8[:], i: i64&, kind: u8) -> i64 {
    let braces = i < src.len && src[i] == '{';
    if braces { i++; }
    let start = i;
    let count = if kind == 'x' { 2 } else if kind == 'u' { 4 } else { 8 };
    var cp = 0;
    while i < src.len {
        if braces && src[i] == '}' || !braces && i-start == count { break; }
        let d = ascii::hex_value(src[i]);
        if d < 0 { return -1; }
        cp = cp*16+d;
        if cp > 0x10ffff { return -1; }
        i++;
    }
    if cp >= 0xd800 && cp <= 0xdfff { return -1; }
    if braces {
        if i == start || i == src.len { return -1; }
        i++;
    } else if i-start != count { return -1; }
    return cp;
}

fn byte_escape(value: i64, out: u8[>..]&) {
    let digits = "0123456789abcdef";
    out.append("\\x");
    out.push(digits[value/16]);
    out.push(digits[value%16]);
}

fn scalar_atom(src: const u8[:], i: i64&) -> i64 {
    if i >= src.len { return -1; }
    if src[i] == '\\' {
        i++;
        if i >= src.len { return -1; }
        let c = src[i];
        i++;
        if c == 'x' || c == 'u' || c == 'U' { return hex_scalar(src,i,c); }
        if c == 'a' { return 7; }
        if c == 'f' { return 12; }
        if c == 'v' { return 11; }
        if c == 't' { return 9; }
        if c == 'n' { return 10; }
        if c == 'r' { return 13; }
        if c >= 0x21 && c < 0x7f && !ascii::is_alnum(c) { return c; }
        return -1;
    }
    let c = src[i];
    if (c == '&' || c == '-' || c == '~') && i+1 < src.len && src[i+1] == c { return -1; }
    var cp: u32 = 0;
    var width = 0;
    if !unicode::decode_rune(src,i,cp,width) { return -1; }
    i += width;
    return cp;
}

fn class_intervals(src: const u8[:], ranges: Interval[>..]&) -> bool {
    var i = 0;
    var seen: bool[128] = [false;128];
    while i < src.len {
        if src[i] == '\\' && i+1 < src.len {
            let c = src[i+1];
            let kind = c | 32;
            if kind == 'w' || kind == 'd' || kind == 's' {
                i += 2;
                if seen[c] { continue; }
                seen[c] = true;
                let values = if kind == 'w' { regex_classes::WORD_RANGES[..] }
                            else if kind == 'd' { regex_classes::DECIMAL_RANGES[..] }
                            else { regex_classes::SPACE_RANGES[..] };
                var next = 0;
                for pair in values.len/2 {
                    let lo = values[2*pair];
                    let hi = values[2*pair+1];
                    if kind == c { ranges.push(Interval { lo:lo,hi:hi }); }
                    else if next < lo { ranges.push(Interval { lo:next,hi:lo-1 }); }
                    next = hi+1;
                }
                if kind != c { ranges.push(Interval { lo:next,hi:0x10ffff }); }
                continue;
            }
        }
        let lo = scalar_atom(src,i);
        if lo < 0 { return false; }
        var hi = lo;
        if i+1 < src.len && src[i] == '-' {
            i++;
            if src[i] == '-' { return false; }
            hi = scalar_atom(src,i);
            if hi < lo { return false; }
        }
        ranges.push(Interval { lo:lo,hi:hi });
    }
    return ranges.len > 0;
}

fn merge_intervals(ranges: Interval[>..]&) {
    sort(ranges[..]) { a,b => a.lo < b.lo }
    var n = 0;
    for i in ranges.len {
        let item = ranges[i];
        if n > 0 && item.lo <= ranges[n-1].hi+1 {
            ranges[n-1].hi = max(ranges[n-1].hi,item.hi);
        } else { ranges[n] = item; n++; }
    }
    while ranges.len > n { ranges.pop(); }
}

// Cycles have at most four members in the pinned table. Intersect sorted
// intervals in one pass and merge before advancing to the next member.
fn fold_intervals(ranges: Interval[>..]&) {
    let cycles = regex_classes::FOLD[..];
    for pass in 3 {
        let old = ranges.len;
        var pos = 0;
        for i in old {
            let item = ranges[i];
            while pos < cycles.len && cycles[pos+1] < item.lo { pos += 3; }
            var j = pos;
            while j < cycles.len && cycles[j] <= item.hi {
                let lo = max(item.lo,cycles[j]);
                let hi = min(item.hi,cycles[j+1]);
                let delta = cycles[j+2];
                if lo+delta < item.lo || hi+delta > item.hi {
                    ranges.push(Interval { lo:lo+delta,hi:hi+delta });
                }
                j += 3;
            }
        }
        if old == ranges.len { break; }
        merge_intervals(ranges);
    }
}

// On a fixed-width UTF-8 band, each aligned block of 64^n scalars
// has n independent continuation bytes. Split edges at block boundaries.
fn emit_band(first: i64, last: i64, out: u8[>..]&, emitted: bool&) -> bool {
    var cp = first;
    var encoded: u8[>..] = [];
    while cp <= last {
        if out.len > 65536 { return false; }
        encoded.clear();
        if !unicode::encode_rune(cp as! u32,encoded) { return false; }
        var span = 1;
        var tail = 0;
        while tail+1 < encoded.len && cp%(span*64) == 0 && cp+span*64-1 <= last {
            span *= 64;
            tail++;
        }
        let index = encoded.len-tail-1;
        let count = (last-cp+1)/span;
        let slots = if index == 0 { count } else { min(count,64-(cp/span)%64) };
        if emitted { out.push('|'); }
        emitted = true;
        for j in index { byte_escape(encoded[j],out); }
        if slots > 1 { out.push('['); }
        byte_escape(encoded[index],out);
        if slots > 1 {
            out.push('-');
            byte_escape(encoded[index]+slots-1,out);
            out.push(']');
        }
        for j in tail { out.append("[\\x80-\\xbf]"); }
        cp += span*slots;
    }
    return true;
}

fn emit_interval(lo: i64, hi: i64, out: u8[>..]&, emitted: bool&) -> bool {
    let starts = [0,0x80,0x800,0xe000,0x10000];
    let ends = [0x7f,0x7ff,0xd7ff,0xffff,0x10ffff];
    for start,i in starts {
        if lo <= ends[i] && hi >= start && !emit_band(max(start,lo),min(ends[i],hi),out,emitted) { return false; }
    }
    return true;
}

fn render_ranges(body: const u8[:], inverse: bool, fold: bool, out: u8[>..]&) -> bool {
    var ranges: Interval[>..] = [];
    if !class_intervals(body,ranges) { return false; }
    merge_intervals(ranges);
    if fold { fold_intervals(ranges); }
    out.append("(?:");
    var emitted = false;
    var next = 0;
    for item in ranges {
        let lo = if inverse { next } else { item.lo };
        let hi = if inverse { item.lo-1 } else { item.hi };
        if !emit_interval(lo,hi,out,emitted) { return false; }
        next = item.hi+1;
    }
    if inverse && !emit_interval(next,0x10ffff,out,emitted) { return false; }
    if !emitted { out.append("[^\\x00-\\xff]"); }
    out.push(')');
    return out.len <= 65536;
}
