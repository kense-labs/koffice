// Pure-K Microsoft Compound File Binary Format (OLE2 / CFBF v3 & v4) Reader & Writer.
// Layer 1 container for legacy .doc / .xls / .ppt, Kingsoft .wps / .et / .dps,
// and ECMA-376 Agile Encrypted OOXML packages (EncryptionInfo + EncryptedPackage).
namespace cfbf;
import std;
import koffice_policy;

const MAX_CFBF_FILE: i64 = 20971520;    // 20 MiB hard ceiling
const MAX_CFBF_STREAMS: i64 = 1024;
const MAX_FAT_SECTORS: i64 = 40960;

const SECT_MAXREG: u32 = 0xFFFFFFFA;
const SECT_DIFAT: u32  = 0xFFFFFFFC;
const SECT_FAT: u32    = 0xFFFFFFFD;
const SECT_ENDOFCHAIN: u32 = 0xFFFFFFFE;
const SECT_FREESECT: u32   = 0xFFFFFFFF;

const OBJ_UNKNOWN: u8 = 0;
const OBJ_STORAGE: u8 = 1;
const OBJ_STREAM: u8  = 2;
const OBJ_ROOT: u8    = 5;

const NOSTREAM: u32 = 0xFFFFFFFF;

// Provably valid CFBF sector shift (9 -> 512B for v3, 12 -> 4096B for v4).
fn cfbf_sector_shift_ok(shift: i64) -> bool
    ensures valid: result == (shift == 9 || shift == 12)
{
    return shift == 9 || shift == 12;
}

// Provably overflow-free byte offset for regular sector `sid` in v3/v4 compound files.
fn cfbf_sector_offset(sid: i64, sector_size: i64) -> i64
    requires valid: sid >= 0 && sid <= 131072 && (sector_size == 512 || sector_size == 4096)
    ensures at_least_header: result >= 512
    ensures exact_formula: result == (sid + 1) * sector_size
{
    return (sid + 1) * sector_size;
}

// Provably bounded FAT chain step guard (prevents infinite loops on cyclic corrupt FATs).
fn cfbf_chain_step_ok(steps: i64, max_steps: i64) -> bool
    requires valid: steps >= 0 && max_steps >= 1 && max_steps <= 131072
    ensures bounded: result == (steps < max_steps)
{
    return steps < max_steps;
}

struct DirEntry {
    name_off: i64 = 0,
    name_len: i64 = 0,
    obj_type: u8 = OBJ_UNKNOWN,
    start_sector: u32 = SECT_ENDOFCHAIN,
    stream_size: i64 = 0,
}

root struct CompoundFile {
    major_version: i64 = 3,
    sector_size: i64 = 512,
    mini_sector_size: i64 = 64,
    mini_cutoff: i64 = 4096,
    raw: u8[>..] = [],
    fat: u32[>..] = [],
    minifat: u32[>..] = [],
    ministream: u8[>..] = [],
    names: u8[>..] = [],
    entries: DirEntry[>..] = [],
}

struct StreamInput {
    name_off: i64 = 0,
    name_len: i64 = 0,
    data_off: i64 = 0,
    data_len: i64 = 0,
}

root struct StreamBuilder {
    names: u8[>..] = [],
    data: u8[>..] = [],
    items: StreamInput[>..] = [],
}

fn builder_add(b: StreamBuilder&, name: const u8[:], payload: const u8[:]) -> bool {
    if name.len == 0 || name.len > 31 || b.items.len >= MAX_CFBF_STREAMS { return false; }
    if b.data.len + payload.len > MAX_CFBF_FILE { return false; }
    let noff = b.names.len;
    b.names.append(name);
    let doff = b.data.len;
    b.data.append(payload);
    b.items.push(StreamInput {
        name_off: noff,
        name_len: name.len,
        data_off: doff,
        data_len: payload.len,
    });
    return true;
}

fn rd_u16(b: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 2 > b.len { return 0; }
    return (b[off] as u32) | ((b[off + 1] as u32) << 8);
}

fn rd_u32(b: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > b.len { return 0; }
    return (b[off] as u32) | ((b[off + 1] as u32) << 8)
         | ((b[off + 2] as u32) << 16) | ((b[off + 3] as u32) << 24);
}

fn wr_u16(b: u8[:], off: i64, v: u32) {
    b[off] = (v & 0xFF) as! u8;
    b[off + 1] = ((v >> 8) & 0xFF) as! u8;
}

fn wr_u32(b: u8[:], off: i64, v: u32) {
    b[off] = (v & 0xFF) as! u8;
    b[off + 1] = ((v >> 8) & 0xFF) as! u8;
    b[off + 2] = ((v >> 16) & 0xFF) as! u8;
    b[off + 3] = ((v >> 24) & 0xFF) as! u8;
}

// Decode a UTF-16LE CFBF directory entry name into UTF-8.
fn decode_utf16le_name(raw: const u8[:], byte_len: i64, out: u8[>..]&) -> bool {
    if byte_len < 0 || byte_len > 64 || (byte_len % 2) != 0 { return false; }
    var n = byte_len;
    if n >= 2 && raw[n - 2] == 0 && raw[n - 1] == 0 { n -= 2; }
    var i: i64 = 0;
    while i < n {
        let cu: i64 = rd_u16(raw, i) as i64;
        if cu < 0x80 {
            out.push(cu as! u8);
        } else if cu < 0x800 {
            out.push((0xC0 | (cu >> 6)) as! u8);
            out.push((0x80 | (cu & 0x3F)) as! u8);
        } else {
            out.push((0xE0 | (cu >> 12)) as! u8);
            out.push((0x80 | ((cu >> 6) & 0x3F)) as! u8);
            out.push((0x80 | (cu & 0x3F)) as! u8);
        }
        i += 2;
    }
    return true;
}

// Read a chain of regular sectors from `raw` following `fat`.
fn read_fat_chain(
    raw: const u8[:],
    fat: const u32[:],
    sector_size: i64,
    start: u32,
    max_bytes: i64,
    out: u8[>..]&
) -> bool {
    out.clear();
    if start == SECT_ENDOFCHAIN || start == SECT_FREESECT { return true; }
    let max_steps = min(fat.len + 1, MAX_FAT_SECTORS);
    if max_steps < 1 { return false; }
    var cur = start;
    var steps: i64 = 0;
    while cur != SECT_ENDOFCHAIN {
        if !cfbf_chain_step_ok(steps, max_steps) { out.clear(); return false; }
        let sid = cur as i64;
        if sid < 0 || sid >= fat.len || sid > 131072 { out.clear(); return false; }
        let off = cfbf_sector_offset(sid, sector_size);
        if off + sector_size > raw.len { out.clear(); return false; }
        let remain = max_bytes - out.len;
        if remain <= 0 { break; }
        let take = min(sector_size, remain);
        out.append(raw[off..off + take]);
        cur = fat[sid];
        steps++;
    }
    return true;
}

// Read a chain of 64-byte mini sectors from `ministream` following `minifat`.
fn read_mini_chain(
    ministream: const u8[:],
    minifat: const u32[:],
    mini_size: i64,
    start: u32,
    size: i64,
    out: u8[>..]&
) -> bool {
    out.clear();
    if size == 0 { return true; }
    let max_steps = min(minifat.len + 1, MAX_FAT_SECTORS);
    if max_steps < 1 { return false; }
    var cur = start;
    var steps: i64 = 0;
    while cur != SECT_ENDOFCHAIN && out.len < size {
        if !cfbf_chain_step_ok(steps, max_steps) { out.clear(); return false; }
        let sid = cur as i64;
        if sid < 0 || sid >= minifat.len { out.clear(); return false; }
        let off = sid * mini_size;
        if off + mini_size > ministream.len { out.clear(); return false; }
        let take = min(mini_size, size - out.len);
        out.append(ministream[off..off + take]);
        cur = minifat[sid];
        steps++;
    }
    return out.len == size;
}

// Parse a complete OLE2 / CFBF v3 or v4 compound file (multi-FAT, DIFAT, MiniFAT, Directory).
fn open(raw: const u8[:], doc: CompoundFile&) -> bool {
    doc.major_version = 3;
    doc.sector_size = 512;
    doc.mini_sector_size = 64;
    doc.mini_cutoff = 4096;
    doc.raw.clear();
    doc.fat.clear();
    doc.minifat.clear();
    doc.ministream.clear();
    doc.names.clear();
    doc.entries.clear();
    if raw.len < 512 || raw.len > MAX_CFBF_FILE { return false; }
    let sig: u8[8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for i in 8 { if raw[i] != sig[i] { return false; } }
    let byte_order = rd_u16(raw, 28);
    if byte_order != 0xFFFE { return false; }
    let major = rd_u16(raw, 26) as i64;
    let shift = rd_u16(raw, 30) as i64;
    let mini_shift = rd_u16(raw, 32) as i64;
    if (major != 3 && major != 4) || !cfbf_sector_shift_ok(shift) || mini_shift != 6 { return false; }
    let sector_size: i64 = if shift == 9 { 512 } else { 4096 };
    if raw.len < sector_size { return false; }

    let num_fat_sectors = rd_u32(raw, 44) as i64;
    let first_dir_sector = rd_u32(raw, 48);
    let mini_cutoff = rd_u32(raw, 56) as i64;
    let first_minifat = rd_u32(raw, 60);
    let num_minifat = rd_u32(raw, 64) as i64;
    let first_difat = rd_u32(raw, 68);
    let num_difat = rd_u32(raw, 72) as i64;

    if num_fat_sectors < 1 || num_fat_sectors > MAX_FAT_SECTORS || mini_cutoff < 0 { return false; }

    doc.major_version = major;
    doc.sector_size = sector_size;
    doc.mini_sector_size = 64;
    doc.mini_cutoff = mini_cutoff;
    doc.raw.append(raw);

    // 1. Collect FAT sector IDs from header DIFAT (109 entries) + chained DIFAT sectors
    var fat_sids: u32[>..] = [];
    for i in 109 {
        let sid = rd_u32(raw, 76 + i * 4);
        if sid != SECT_FREESECT && sid != SECT_ENDOFCHAIN && fat_sids.len < num_fat_sectors {
            fat_sids.push(sid);
        }
    }
    var cur_difat = first_difat;
    var dsteps: i64 = 0;
    let entries_per_difat = (sector_size / 4) - 1;
    while cur_difat != SECT_ENDOFCHAIN && cur_difat != SECT_FREESECT && dsteps < num_difat && fat_sids.len < num_fat_sectors {
        let dsid = cur_difat as i64;
        if dsid < 0 || dsid > 131072 { return false; }
        let doff = cfbf_sector_offset(dsid, sector_size);
        if doff + sector_size > raw.len { return false; }
        for i in entries_per_difat {
            let sid = rd_u32(raw, doff + i * 4);
            if sid != SECT_FREESECT && sid != SECT_ENDOFCHAIN && fat_sids.len < num_fat_sectors {
                fat_sids.push(sid);
            }
        }
        cur_difat = rd_u32(raw, doff + entries_per_difat * 4);
        dsteps++;
    }
    if fat_sids.len == 0 { return false; }

    // 2. Assemble FAT table
    let entries_per_sect = sector_size / 4;
    for fsid in fat_sids {
        let sid = fsid as i64;
        if sid < 0 || sid > 131072 { return false; }
        let off = cfbf_sector_offset(sid, sector_size);
        if off + sector_size > raw.len { return false; }
        for j in entries_per_sect {
            doc.fat.push(rd_u32(raw, off + j * 4));
        }
    }

    // 3. Read Directory stream and decode 128-byte entries
    var dir_bytes: u8[>..] = [];
    if !read_fat_chain(raw, doc.fat[..], sector_size, first_dir_sector, MAX_CFBF_FILE, dir_bytes) {
        return false;
    }
    let dir_count = dir_bytes.len / 128;
    if dir_count < 1 { return false; }
    for di in dir_count {
        let base = di * 128;
        let otype = dir_bytes[base + 66];
        if otype == OBJ_UNKNOWN { continue; }
        let name_bytes = rd_u16(dir_bytes[..], base + 64) as i64;
        let noff = doc.names.len;
        if !decode_utf16le_name(dir_bytes[base..base + 64], name_bytes, doc.names) { return false; }
        let nlen = doc.names.len - noff;
        let start_s = rd_u32(dir_bytes[..], base + 116);
        let sz_lo = rd_u32(dir_bytes[..], base + 120) as i64;
        let sz_hi = if major == 4 { rd_u32(dir_bytes[..], base + 124) as i64 } else { 0 };
        let sz = sz_lo | (sz_hi << 32);
        if sz < 0 || sz > MAX_CFBF_FILE { return false; }
        doc.entries.push(DirEntry {
            name_off: noff,
            name_len: nlen,
            obj_type: otype,
            start_sector: start_s,
            stream_size: sz,
        });
    }

    // 4. Load MiniFAT and Root Entry MiniStream if present
    if first_minifat != SECT_ENDOFCHAIN && first_minifat != SECT_FREESECT && num_minifat > 0 {
        var mf_bytes: u8[>..] = [];
        if !read_fat_chain(raw, doc.fat[..], sector_size, first_minifat, num_minifat * sector_size, mf_bytes) {
            return false;
        }
        let mf_entries = mf_bytes.len / 4;
        for i in mf_entries { doc.minifat.push(rd_u32(mf_bytes[..], i * 4)); }
    }
    if doc.entries.len > 0 && doc.entries[0].obj_type == OBJ_ROOT && doc.entries[0].stream_size > 0 {
        if !read_fat_chain(raw, doc.fat[..], sector_size, doc.entries[0].start_sector, doc.entries[0].stream_size, doc.ministream) {
            return false;
        }
    }
    return true;
}

fn entry_name(doc: const CompoundFile&, idx: i64) -> const u8[:] {
    let e = doc.entries[idx];
    return doc.names[e.name_off..e.name_off + e.name_len];
}

// Find a stream entry index by exact name (returns -1 if absent).
fn find_stream(doc: const CompoundFile&, name: const u8[:]) -> i64 {
    for e, i in doc.entries {
        if e.obj_type == OBJ_STREAM && entry_name(doc, i) == name { return i; }
    }
    return -1;
}

// Extract the full byte payload of a named stream (transparently handles regular FAT and MiniFAT).
fn read_stream(doc: const CompoundFile&, name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let idx = find_stream(doc, name);
    if idx < 0 { return false; }
    let e = doc.entries[idx];
    if e.stream_size == 0 { return true; }
    if e.stream_size < doc.mini_cutoff && doc.ministream.len > 0 && doc.minifat.len > 0 {
        return read_mini_chain(doc.ministream[..], doc.minifat[..], doc.mini_sector_size, e.start_sector, e.stream_size, out);
    }
    if !read_fat_chain(doc.raw[..], doc.fat[..], doc.sector_size, e.start_sector, e.stream_size, out) {
        return false;
    }
    return out.len == e.stream_size;
}

// Write a UTF-16LE directory name into a 128-byte directory entry slot.
fn write_dir_entry(
    buf: u8[:],
    slot: i64,
    name: const u8[:],
    obj_type: u8,
    left_id: u32,
    right_id: u32,
    child_id: u32,
    start_sector: u32,
    stream_size: i64
) {
    let base = slot * 128;
    var k: i64 = 0;
    for ch in name {
        if k >= 31 { break; }
        buf[base + k * 2] = ch;
        buf[base + k * 2 + 1] = 0;
        k++;
    }
    // Null terminator
    buf[base + k * 2] = 0;
    buf[base + k * 2 + 1] = 0;
    wr_u16(buf, base + 64, ((k + 1) * 2) as u32);
    buf[base + 66] = obj_type;
    buf[base + 67] = 1; // black node
    wr_u32(buf, base + 68, left_id);
    wr_u32(buf, base + 72, right_id);
    wr_u32(buf, base + 76, child_id);
    wr_u32(buf, base + 116, start_sector);
    wr_u32(buf, base + 120, (stream_size & 0xFFFFFFFF) as u32);
}

// Build a standards-compliant CFBF v3 (512B sector, multi-FAT capable) compound file from StreamBuilder.
// Sets mini_cutoff = 0 so all streams live in regular FAT sectors (valid per MS-CFB §2.2, zero MiniFAT overhead).
fn build(b: const StreamBuilder&, out: u8[>..]&) -> bool {
    out.clear();
    if b.items.len == 0 || b.items.len > MAX_CFBF_STREAMS { return false; }

    let total_entries = 1 + b.items.len;
    let dir_sectors = (total_entries + 3) / 4; // 4 x 128B entries per 512B sector

    // Calculate data sectors required
    var data_sectors: i64 = 0;
    var stream_starts: u32[>..] = [];
    for item in b.items {
        if item.data_len == 0 {
            stream_starts.push(SECT_ENDOFCHAIN);
        } else {
            stream_starts.push((dir_sectors + data_sectors) as u32);
            data_sectors += (item.data_len + 511) / 512;
        }
    }

    // Solve number of FAT sectors needed (128 u32 entries per 512B FAT sector; up to 109 header DIFAT entries = ~7 MiB,
    // plus chained DIFAT if needed for up to 20 MiB).
    var fat_sectors: i64 = 1;
    var difat_sectors: i64 = 0;
    loop {
        let total_used = dir_sectors + data_sectors + fat_sectors + difat_sectors;
        let need_fat = (total_used + 127) / 128;
        let need_difat = if need_fat > 109 { (need_fat - 109 + 126) / 127 } else { 0 };
        if need_fat == fat_sectors && need_difat == difat_sectors { break; }
        fat_sectors = need_fat;
        difat_sectors = need_difat;
    }

    let first_fat_sector = dir_sectors + data_sectors;
    let first_difat_sector = first_fat_sector + fat_sectors;
    let total_sectors = first_difat_sector + difat_sectors;
    let file_size = (total_sectors + 1) * 512;
    if file_size > MAX_CFBF_FILE { return false; }

    out.resize(file_size, 0);

    // 1. Write 512-byte CFBF v3 Header
    let sig: u8[8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for i in 8 { out[i] = sig[i]; }
    wr_u16(out[..], 24, 0x003E); // minor version
    wr_u16(out[..], 26, 0x0003); // major version 3
    wr_u16(out[..], 28, 0xFFFE); // little-endian
    wr_u16(out[..], 30, 9);      // 512B sectors
    wr_u16(out[..], 32, 6);      // 64B mini sectors
    wr_u32(out[..], 44, fat_sectors as u32);
    wr_u32(out[..], 48, 0);      // first directory sector = 0
    wr_u32(out[..], 56, 0);      // mini stream cutoff = 0 (all regular FAT)
    wr_u32(out[..], 60, SECT_ENDOFCHAIN);
    wr_u32(out[..], 64, 0);
    wr_u32(out[..], 68, if difat_sectors > 0 { first_difat_sector as u32 } else { SECT_ENDOFCHAIN });
    wr_u32(out[..], 72, difat_sectors as u32);
    for i in 109 {
        let v = if i < fat_sectors { (first_fat_sector + i) as u32 } else { SECT_FREESECT };
        wr_u32(out[..], 76 + i * 4, v);
    }

    // 2. Write Directory sectors (Root Entry at slot 0, streams at slots 1..N linked via right_id)
    let dir_base = 512;
    write_dir_entry(out[dir_base..], 0, "Root Entry", OBJ_ROOT, NOSTREAM, NOSTREAM, 1, SECT_ENDOFCHAIN, 0);
    for item, idx in b.items {
        let next_sib = if idx + 1 < b.items.len { (idx + 2) as u32 } else { NOSTREAM };
        let sname = b.names[item.name_off..item.name_off + item.name_len];
        write_dir_entry(out[dir_base..], idx + 1, sname, OBJ_STREAM, NOSTREAM, next_sib, NOSTREAM, stream_starts[idx], item.data_len);
    }

    // 3. Write Stream payload sectors
    var cur_s = dir_sectors;
    for item in b.items {
        if item.data_len == 0 { continue; }
        let dst_off = cfbf_sector_offset(cur_s, 512);
        for k in item.data_len {
            out[dst_off + k] = b.data[item.data_off + k];
        }
        cur_s += (item.data_len + 511) / 512;
    }

    // 4. Write FAT sectors
    let fat_entries = fat_sectors * 128;
    var fat_tbl: u32[>..] = [];
    fat_tbl.resize(fat_entries, SECT_FREESECT);
    // Directory chain
    for i in dir_sectors {
        fat_tbl[i] = if i + 1 < dir_sectors { (i + 1) as u32 } else { SECT_ENDOFCHAIN };
    }
    // Stream chains
    var ds = dir_sectors;
    for item in b.items {
        if item.data_len == 0 { continue; }
        let n = (item.data_len + 511) / 512;
        for k in n {
            fat_tbl[ds + k] = if k + 1 < n { (ds + k + 1) as u32 } else { SECT_ENDOFCHAIN };
        }
        ds += n;
    }
    // Mark FAT and DIFAT sectors
    for i in fat_sectors { fat_tbl[first_fat_sector + i] = SECT_FAT; }
    for i in difat_sectors { fat_tbl[first_difat_sector + i] = SECT_DIFAT; }

    for fi in fat_sectors {
        let foff = cfbf_sector_offset(first_fat_sector + fi, 512);
        for j in 128 {
            wr_u32(out[..], foff + j * 4, fat_tbl[fi * 128 + j]);
        }
    }

    // 5. Write chained DIFAT sectors if > 109 FAT sectors
    var fat_cursor: i64 = 109;
    for di in difat_sectors {
        let doff = cfbf_sector_offset(first_difat_sector + di, 512);
        for j in 127 {
            let v = if fat_cursor < fat_sectors { (first_fat_sector + fat_cursor) as u32 } else { SECT_FREESECT };
            wr_u32(out[..], doff + j * 4, v);
            fat_cursor++;
        }
        let next_d = if di + 1 < difat_sectors { (first_difat_sector + di + 1) as u32 } else { SECT_ENDOFCHAIN };
        wr_u32(out[..], doff + 127 * 4, next_d);
    }

    return true;
}
