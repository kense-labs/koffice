// Pure-K legacy binary format inspector (DOC / XLS / PPT / WPS / ET / DPS over CFBF)
// and BIFF8 RK / SST shared string table decoders.
namespace legacy;
import std;
import binary;
import .cfbf;

const KIND_UNKNOWN: i64 = 0;
const KIND_DOC: i64 = 1;
const KIND_XLS: i64 = 2;
const KIND_PPT: i64 = 3;
const KIND_WPS: i64 = 4;
const KIND_ET: i64 = 5;
const KIND_DPS: i64 = 6;
const KIND_ENCRYPTED: i64 = 7;

const BIFF8_SST: u32 = 0x00FC;

struct LegacyInfo {
    kind: i64 = KIND_UNKNOWN,
    stream_count: i64 = 0,
    has_macros: bool = false,
    encrypted: bool = false,
}

fn inspect_cfbf(raw: const u8[:], info: LegacyInfo&) -> bool {
    info = LegacyInfo { .. };
    var doc = cfbf::CompoundFile { .. };
    if !cfbf::open(raw, doc) { return false; }
    info.stream_count = doc.entries.len;

    var has_word = false;
    var has_workbook = false;
    var has_ppt = false;
    var has_wps = false;
    var has_et = false;
    var has_dps = false;

    for e, idx in doc.entries {
        let name = cfbf::entry_name(doc, idx);
        if name == "EncryptionInfo" || name == "EncryptedPackage" {
            info.encrypted = true;
        } else if name == "Macros" || name == "_VBA_PROJECT_CUR" || name == "VBA" {
            info.has_macros = true;
        } else if name == "WordDocument" {
            has_word = true;
        } else if name == "Workbook" || name == "Book" {
            has_workbook = true;
        } else if name == "PowerPoint Document" {
            has_ppt = true;
        } else if name == "WPS" || name == "KingsoftWPS" {
            has_wps = true;
        } else if name == "KingsoftET" {
            has_et = true;
        } else if name == "KingsoftDPS" {
            has_dps = true;
        }
    }

    if info.encrypted { info.kind = KIND_ENCRYPTED; }
    else if has_wps { info.kind = KIND_WPS; }
    else if has_et { info.kind = KIND_ET; }
    else if has_dps { info.kind = KIND_DPS; }
    else if has_word { info.kind = KIND_DOC; }
    else if has_workbook { info.kind = KIND_XLS; }
    else if has_ppt { info.kind = KIND_PPT; }
    return true;
}

// Decode a 32-bit BIFF8 RK numeric value (integer or IEEE-754 top-30 bits, optional /100).
fn decode_biff8_rk(rk: u32) -> f64 {
    let div100 = (rk & 1) != 0;
    let is_int = (rk & 2) != 0;
    var val: f64 = 0.0;
    if is_int {
        // Signed 30-bit integer in bits 31..2
        let raw_i: i64 = (rk as i64) >> 2;
        let signed_i: i64 = if (rk & 0x80000000) != 0 { raw_i - 1073741824 } else { raw_i };
        val = signed_i;
    } else {
        // Top 30 bits of IEEE-754 double (bits 0..1 masked off, shifted left by 32)
        let bits: u64 = ((rk & 0xFFFFFFFC) as u64) << 32;
        val = binary::f64_of_bits(bits);
    }
    return if div100 { val / 100.0 } else { val };
}

fn append_utf8_cp(out: u8[>..]&, cp: i64) {
    if cp < 0x80 {
        out.push(cp as! u8);
    } else if cp < 0x800 {
        out.push((0xC0 | (cp >> 6)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else {
        out.push((0xE0 | (cp >> 12)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    }
}

// Decode a single BIFF8 SST (0x00FC) record payload into newline-separated UTF-8 entries.
// Supports both 8-bit compressed Latin-1 and 16-bit UTF-16LE strings with strict bounds.
fn decode_biff8_sst_record(payload: const u8[:], count_out: i64&, out_lines: u8[>..]&) -> bool {
    count_out = 0;
    out_lines.clear();
    if payload.len < 8 { return false; }
    let unique_count: i64 = binary::u32le(payload, 4);
    if unique_count < 0 || unique_count > 65536 { return false; }
    var pos: i64 = 8;
    for idx in unique_count {
        if pos + 3 > payload.len { return false; }
        let cch: i64 = binary::u16le(payload, pos);
        let flags = payload[pos + 2];
        pos += 3;
        let is_utf16 = (flags & 0x01) != 0;
        let has_ext = (flags & 0x04) != 0;
        let has_rich = (flags & 0x08) != 0;
        var rich_runs: i64 = 0;
        var ext_bytes: i64 = 0;
        if has_rich {
            if pos + 2 > payload.len { return false; }
            rich_runs = binary::u16le(payload, pos);
            pos += 2;
        }
        if has_ext {
            if pos + 4 > payload.len { return false; }
            ext_bytes = binary::u32le(payload, pos);
            pos += 4;
        }
        let byte_len = if is_utf16 { cch * 2 } else { cch };
        if byte_len < 0 || pos + byte_len > payload.len { return false; }
        if idx > 0 { out_lines.push('\n'); }
        if is_utf16 {
            for k in cch {
                let cu: i64 = binary::u16le(payload, pos + k * 2);
                append_utf8_cp(out_lines, cu);
            }
        } else {
            for k in cch {
                append_utf8_cp(out_lines, payload[pos + k]);
            }
        }
        pos += byte_len;
        let tail = rich_runs * 4 + ext_bytes;
        if tail < 0 || pos + tail > payload.len { return false; }
        pos += tail;
        count_out++;
    }
    return true;
}
