// Pure-K RFC 1950 (zlib) + RFC 1951 (DEFLATE) /FlateDecode Decompressor.
// Supports stored (BTYPE=0), fixed Huffman (BTYPE=1), and dynamic Huffman (BTYPE=2) blocks,
// verifies Adler-32 integrity, and enforces Z3-verified hard zip-bomb output ceilings.
namespace pdf;
import std;
import koffice_policy;

const FLATE_DEFAULT_MAX_OUT: i64 = 4194304; // 4 MiB per stream

struct BitReader {
    pos: i64 = 0,
    bit_buf: u64 = 0,
    bit_cnt: i64 = 0,
    err: bool = false,
}

fn br_read_bits(src: const u8[:], br: BitReader&, n: i64) -> i64 {
    if n == 0 { return 0; }
    while br.bit_cnt < n {
        if br.pos >= src.len {
            br.err = true;
            return 0;
        }
        let b: u64 = src[br.pos];
        br.pos++;
        br.bit_buf = br.bit_buf | (b << (br.bit_cnt as u64));
        br.bit_cnt += 8;
    }
    let one: u64 = 1;
    let mask: u64 = (one << (n as u64)) - one;
    let val = (br.bit_buf & mask) as i64;
    br.bit_buf = br.bit_buf >> (n as u64);
    br.bit_cnt -= n;
    return val;
}

fn br_align_byte(br: BitReader&) {
    let drop = br.bit_cnt & 7;
    if drop > 0 {
        br.bit_buf = br.bit_buf >> (drop as u64);
        br.bit_cnt -= drop;
    }
}

struct HuffTable {
    counts: i64[16] = [0; 16],
    symbols: i64[320] = [0; 320],
}

fn huff_build(lengths: const i64[:], n: i64, tbl: HuffTable&) -> bool {
    for i in 16 { tbl.counts[i] = 0; }
    for i in n {
        let l = lengths[i];
        if l < 0 || l > 15 { return false; }
        tbl.counts[l]++;
    }
    if tbl.counts[0] == n { return true; }
    // Verify canonical Kraft inequality (not over-subscribed)
    var left: i64 = 1;
    for l in 1..16 {
        left = (left << 1) - tbl.counts[l];
        if left < 0 { return false; }
    }
    var offs: i64[16] = [0; 16];
    for l in 1..15 {
        offs[l + 1] = offs[l] + tbl.counts[l];
    }
    for sym in n {
        let l = lengths[sym];
        if l > 0 {
            let slot = offs[l];
            if slot >= 320 { return false; }
            tbl.symbols[slot] = sym;
            offs[l] = slot + 1;
        }
    }
    return true;
}

fn huff_decode(src: const u8[:], br: BitReader&, tbl: const HuffTable&) -> i64, bool {
    var code: i64 = 0;
    var first: i64 = 0;
    var index: i64 = 0;
    for l in 1..16 {
        code = (code << 1) | br_read_bits(src, br, 1);
        if br.err { return -1, false; }
        let cnt = tbl.counts[l];
        if code - cnt < first {
            let slot = index + (code - first);
            if slot < 0 || slot >= 320 { return -1, false; }
            return tbl.symbols[slot], true;
        }
        index += cnt;
        first = (first + cnt) << 1;
    }
    return -1, false;
}

fn inflate_codes(
    src: const u8[:],
    br: BitReader&,
    litlen: const HuffTable&,
    dist_tbl: const HuffTable&,
    max_out: i64,
    out: u8[>..]&
) -> bool {
    let len_base: i64[29] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    ];
    let len_extra: i64[29] = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    ];
    let dist_base: i64[30] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
    ];
    let dist_extra: i64[30] = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    ];
    loop {
        let sym, ok = huff_decode(src, br, litlen);
        if !ok || sym < 0 { return false; }
        if sym < 256 {
            if !policy::flate_output_bounded(out.len + 1, max_out) { return false; }
            out.push(sym as! u8);
        } else if sym == 256 {
            return true;
        } else {
            let li = sym - 257;
            if li < 0 || li >= 29 { return false; }
            let length = len_base[li] + br_read_bits(src, br, len_extra[li]);
            if br.err { return false; }
            let dsym, okd = huff_decode(src, br, dist_tbl);
            if !okd || dsym < 0 || dsym >= 30 { return false; }
            let dist = dist_base[dsym] + br_read_bits(src, br, dist_extra[dsym]);
            if br.err || dist <= 0 || dist > out.len { return false; }
            if !policy::flate_output_bounded(out.len + length, max_out) { return false; }
            for _ in length {
                let b = out[out.len - dist];
                out.push(b);
            }
        }
    }
}

// Inflate raw RFC 1951 DEFLATE stream. Returns (ok, bytes_consumed_from_src).
fn inflate_raw(src: const u8[:], max_out: i64, out: u8[>..]&) -> bool, i64 {
    out.clear();
    if !policy::flate_output_bounded(0, max_out) { return false, 0; }
    var br = BitReader { .. };
    loop {
        let bfinal = br_read_bits(src, br, 1);
        let btype = br_read_bits(src, br, 2);
        if br.err { return false, 0; }

        if btype == 0 {
            // Uncompressed stored block
            br_align_byte(br);
            let len_lo = br_read_bits(src, br, 8);
            let len_hi = br_read_bits(src, br, 8);
            let nlen_lo = br_read_bits(src, br, 8);
            let nlen_hi = br_read_bits(src, br, 8);
            if br.err { return false, 0; }
            let blen = len_lo | (len_hi << 8);
            let bnlen = nlen_lo | (nlen_hi << 8);
            if (blen ^ bnlen) != 0xFFFF { return false, 0; }
            if !policy::flate_output_bounded(out.len + blen, max_out) { return false, 0; }
            for _ in blen {
                let b = br_read_bits(src, br, 8);
                if br.err { return false, 0; }
                out.push(b as! u8);
            }
        } else if btype == 1 {
            // Fixed Huffman codes
            var ll: i64[288] = [0; 288];
            for i in 0..144 { ll[i] = 8; }
            for i in 144..256 { ll[i] = 9; }
            for i in 256..280 { ll[i] = 7; }
            for i in 280..288 { ll[i] = 8; }
            var dl: i64[32] = [5; 32];
            var litlen = HuffTable { .. };
            var dist_tbl = HuffTable { .. };
            if !huff_build(ll[..], 288, litlen) || !huff_build(dl[..], 32, dist_tbl) { return false, 0; }
            if !inflate_codes(src, br, litlen, dist_tbl, max_out, out) { return false, 0; }
        } else if btype == 2 {
            // Dynamic Huffman codes
            let hlit = br_read_bits(src, br, 5) + 257;
            let hdist = br_read_bits(src, br, 5) + 1;
            let hclen = br_read_bits(src, br, 4) + 4;
            if br.err || hlit > 286 || hdist > 30 { return false, 0; }
            let cl_order: i64[19] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
            var cl_lens: i64[19] = [0; 19];
            for i in hclen {
                cl_lens[cl_order[i]] = br_read_bits(src, br, 3);
                if br.err { return false, 0; }
            }
            var cl_tbl = HuffTable { .. };
            if !huff_build(cl_lens[..], 19, cl_tbl) { return false, 0; }
            var all_lens: i64[320] = [0; 320];
            var idx = 0;
            let total = hlit + hdist;
            while idx < total {
                let sym, ok = huff_decode(src, br, cl_tbl);
                if !ok { return false, 0; }
                if sym < 16 {
                    all_lens[idx] = sym;
                    idx++;
                } else if sym == 16 {
                    if idx == 0 { return false, 0; }
                    let rep = 3 + br_read_bits(src, br, 2);
                    if br.err || idx + rep > total { return false, 0; }
                    let prev = all_lens[idx - 1];
                    for _ in rep { all_lens[idx] = prev; idx++; }
                } else if sym == 17 {
                    let rep = 3 + br_read_bits(src, br, 3);
                    if br.err || idx + rep > total { return false, 0; }
                    for _ in rep { all_lens[idx] = 0; idx++; }
                } else if sym == 18 {
                    let rep = 11 + br_read_bits(src, br, 7);
                    if br.err || idx + rep > total { return false, 0; }
                    for _ in rep { all_lens[idx] = 0; idx++; }
                } else {
                    return false, 0;
                }
            }
            var litlen = HuffTable { .. };
            var dist_tbl = HuffTable { .. };
            if !huff_build(all_lens[0..hlit], hlit, litlen) { return false, 0; }
            if !huff_build(all_lens[hlit..total], hdist, dist_tbl) { return false, 0; }
            if !inflate_codes(src, br, litlen, dist_tbl, max_out, out) { return false, 0; }
        } else {
            return false, 0;
        }
        if bfinal != 0 { break; }
    }
    br_align_byte(br);
    // Account for any whole bytes buffered in bit_buf
    let consumed = br.pos - (br.bit_cnt / 8);
    return true, consumed;
}

fn adler32(data: const u8[:]) -> u32 {
    var s1: u32 = 1;
    var s2: u32 = 0;
    for b in data {
        s1 = (s1 + b) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    return (s2 << 16) | s1;
}

// Inflate RFC 1950 zlib stream (standard PDF /FlateDecode wrapper) with Adler-32 check & zip-bomb cap.
fn inflate_zlib(src: const u8[:], max_out: i64, out: u8[>..]&) -> bool {
    out.clear();
    if src.len < 6 { return false; }
    let cmf: i64 = src[0];
    let flg: i64 = src[1];
    if (cmf & 0x0F) != 8 { return false; } // Must be DEFLATE
    if (cmf >> 4) > 7 { return false; }    // Window size <= 32K
    if ((cmf << 8) | flg) % 31 != 0 { return false; }
    if (flg & 0x20) != 0 { return false; } // Preset dictionary unsupported
    let ok, consumed = inflate_raw(src[2..], max_out, out);
    if !ok { return false; }
    let trail = 2 + consumed;
    if trail + 4 > src.len { return false; }
    let expected: u32 = ((src[trail] as u32) << 24)
        | ((src[trail + 1] as u32) << 16)
        | ((src[trail + 2] as u32) << 8)
        | src[trail + 3];
    let actual = adler32(out[..]);
    return expected == actual;
}
