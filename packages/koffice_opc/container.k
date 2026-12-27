// Bounded in-memory OPC package container for KOffice.
// Decodes ZIP stored/deflated entries into memory only; supports lossless
// part updates and atomic ZIP repackaging while preserving unedited parts.
namespace opc;
import std;
import archive.zip;
import hash;
import compress.gzip;
import text.unicode;
import koffice_policy;

const MAX_FILE: i64 = 20971520;
const MAX_INFLATED: i64 = 67108864;
const MAX_PARTS: i64 = 4096;
const XML: const u8[:] = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>";
const SCHEMA: const u8[:] = "http://schemas.openxmlformats.org/";
const R: const u8[:] = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
const REL: const u8[:] = "http://schemas.openxmlformats.org/package/2006/relationships";

const KIND_UNKNOWN: i64 = 0;
const KIND_WORD: i64 = 1;
const KIND_SPREADSHEET: i64 = 2;
const KIND_PRESENTATION: i64 = 3;

struct Part {
    key: i64,
    length: i64,
    offset: i64,
    size: i64,
    deleted: bool = false,
}

root struct Book {
    names: u8[>..] = [],
    buffer: u8[>..] = [],
    parts: Part[>..] = [],
}

fn clone_book(src: const Book&, dst: Book&) {
    dst.names.clear();
    dst.buffer.clear();
    dst.parts.clear();
    dst.names.append(src.names[..]);
    dst.buffer.append(src.buffer[..]);
    for p in src.parts { dst.parts.push(p); }
}

fn name(book: const Book&, i: i64) -> const u8[:] {
    let item = book.parts[i];
    return book.names[item.key..item.key + item.length];
}

fn normalize_part_key(key: const u8[:]) -> const u8[:] {
    if key.len > 0 && key[0] == '/' { return key[1..]; }
    return key;
}

fn index(book: const Book&, key: const u8[:]) -> i64 {
    let clean = normalize_part_key(key);
    for p, i in book.parts {
        if !p.deleted && name(book, i) == clean { return i; }
    }
    return -1;
}

fn read(book: const Book&, key: const u8[:]) -> const u8[:] {
    let i = index(book, key);
    if i < 0 { return ""; }
    let item = book.parts[i];
    return book.buffer[item.offset..item.offset + item.size];
}

fn live_bytes(book: const Book&) -> i64 {
    var bytes = 0;
    for part in book.parts {
        if !part.deleted { bytes += part.size; }
    }
    return bytes;
}

// Mutations may retain slices of old XML while appending several parts.
// Reclaim retired versions only at a transaction step boundary. Once at
// least half the buffer is obsolete, the live copy pays for itself.
fn compact(book: Book&) {
    if live_bytes(book)*2 > book.buffer.len { return; }
    var packed: u8[>..] = [];
    for i in book.parts.len {
        let part = book.parts[i];
        if part.deleted {
            book.parts[i].offset = 0;
            book.parts[i].size = 0;
            continue;
        }
        book.parts[i].offset = packed.len;
        packed.append(book.buffer[part.offset..part.offset+part.size]);
    }
    book.buffer.clear();
    book.buffer.append(packed[..]);
}

// Lossless in-memory part mutation: updates an existing part or appends a new one
// without touching any other part's bytes.
fn set_part(book: Book&, key: const u8[:], data: const u8[:]) -> bool {
    let clean = normalize_part_key(key);
    if clean.len == 0 || clean.len > 1024 || !zip::is_safe_path(clean) || !unicode::valid_utf8(clean) {
        return false;
    }
    if ends_with(clean, ".xml") || ends_with(clean, ".rels") {
        if !unicode::valid_utf8(data) || contains(data, 0) || find(data, "<!DOCTYPE") >= 0 || find(data, "<!ENTITY") >= 0 {
            return false;
        }
    }
    let existing = index(book,clean);
    if existing < 0 && book.parts.len >= MAX_PARTS { return false; }
    let at = book.buffer.len;
    if !policy::opc_entry_fits(at,data.len,MAX_INFLATED) { return false; }
    book.buffer.append(data);
    if existing >= 0 {
        var p = book.parts[existing];
        p.offset = at;
        p.size = data.len;
        book.parts[existing] = p;
        return true;
    }
    let key_off = book.names.len;
    book.names.append(clean);
    book.parts.push(Part { key: key_off, length: clean.len, offset: at, size: data.len, deleted: false });
    return true;
}

fn delete_part(book: Book&, key: const u8[:]) -> bool {
    let idx = index(book, key);
    if idx < 0 { return false; }
    var p = book.parts[idx];
    p.deleted = true;
    book.parts[idx] = p;
    return true;
}

// Losslessly repackages every active part in `book` into a valid ZIP/OPC byte stream.
fn save_book(book: const Book&, output: u8[>..]&) -> bool {
    var pack = zip::Writer { .. };
    var count = 0;
    for p, i in book.parts {
        if p.deleted { continue; }
        let k = name(book, i);
        let bytes = book.buffer[p.offset..p.offset + p.size];
        if !zip::writer_add_stored(pack, k, bytes) { return false; }
        count++;
        if pack.buf.len > MAX_FILE { return false; }
    }
    if count == 0 { return false; }
    zip::writer_finish(pack, output);
    return output.len <= MAX_FILE;
}

fn inflate(src: const u8[:], crc: u32, size: i64, out: u8[>..]&) -> bool {
    var member: u8[>..] = [];
    let header: u8[10] = [31, 139, 8, 0, 0, 0, 0, 0, 0, 255];
    member.append(header[..]);
    member.append(src);
    zip::put_u32_le(member, crc);
    zip::put_u32_le(member, size as u32);
    return gzip::decompress(member, max(1, size), out) == size;
}

fn open(raw: const u8[:], book: Book&) -> bool {
    return open_archive(raw,book,MAX_FILE,MAX_INFLATED) && check_xml_parts(book);
}

// Inspection can validate one member after decoding its original UTF-16 bytes.
// The editor and all other members retain the UTF-8 package contract.
fn check_xml_parts(book: const Book&, inspected: i64 = -1) -> bool {
    for _, i in book.parts {
        if i == inspected { continue; }
        let key = name(book, i);
        if ends_with(key, ".xml") || ends_with(key, ".rels") {
            let xml = read(book, key);
            if !unicode::valid_utf8(xml) || contains(xml, 0) || find(xml, "<!DOCTYPE") >= 0 || find(xml, "<!ENTITY") >= 0 {
                return false;
            }
        }
    }
    return index(book, "[Content_Types].xml") >= 0 && index(book, "_rels/.rels") >= 0;
}

fn open_archive(raw: const u8[:], book: Book&, max_file: i64, max_inflated: i64) -> bool {
    if raw.len < 22 || raw.len > max_file || book.parts.len > 0 || max_inflated <= 0 { return false; }
    var trailer = raw.len - 22;
    let start = max(0, trailer - 65535);
    while trailer >= start {
        if zip::read_u32_le(raw, trailer) == zip::SIG_EOCD &&
            trailer + 22 + zip::read_u16_le(raw, trailer + 20) == raw.len { break; }
        trailer--;
    }
    if trailer < start || zip::read_u32_le(raw, trailer + 4) != 0 { return false; }
    let count: i64 = zip::read_u16_le(raw, trailer + 10);
    let offset: i64 = zip::read_u32_le(raw, trailer + 16);
    if !policy::opc_part_count_ok(count) || zip::read_u16_le(raw, trailer + 8) != count ||
        offset + zip::read_u32_le(raw, trailer + 12) != trailer { return false; }
    var cursor = offset;
    for _ in count {
        if cursor + 46 > trailer || zip::read_u32_le(raw, cursor) != zip::SIG_CD { return false; }
        let flags = zip::read_u16_le(raw, cursor + 8);
        let method = zip::read_u16_le(raw, cursor + 10);
        let crc = zip::read_u32_le(raw, cursor + 16);
        let packed: i64 = zip::read_u32_le(raw, cursor + 20);
        let size: i64 = zip::read_u32_le(raw, cursor + 24);
        let len: i64 = zip::read_u16_le(raw, cursor + 28);
        let local: i64 = zip::read_u32_le(raw, cursor + 42);
        let end = cursor + 46 + len + zip::read_u16_le(raw, cursor + 30) + zip::read_u16_le(raw, cursor + 32);
        if (flags & 65) != 0 || (method != 0 && method != 8) || (method == 0 && size != packed) || len == 0 || len > 1024 ||
           end > trailer || local + 30 > offset || zip::read_u32_le(raw, local) != zip::SIG_LOCAL ||
           zip::read_u16_le(raw, local + 6) != flags || zip::read_u16_le(raw, local + 8) != method ||
           zip::read_u16_le(raw, local + 26) != len || !policy::opc_entry_fits(book.buffer.len, size, max_inflated) {
            return false;
        }
        if (flags & 8) == 0 && (zip::read_u32_le(raw, local + 14) != crc ||
            zip::read_u32_le(raw, local + 18) != packed || zip::read_u32_le(raw, local + 22) != size) { return false; }
        let pos = local + 30 + len + zip::read_u16_le(raw, local + 28);
        let key = raw[cursor + 46..cursor + 46 + len];
        if pos + packed > offset || key != raw[local + 30..local + 30 + len] || !zip::is_safe_path(key) ||
           !unicode::valid_utf8(key) || index(book, key) >= 0 || contains(key, 0) { return false; }
        let at = book.buffer.len;
        let bytes = raw[pos..pos + packed];
        if method == 0 { book.buffer.append(bytes); }
        else if !inflate(bytes, crc, size, book.buffer) { return false; }
        if book.buffer.len != at + size || hash::crc32(book.buffer[at..]) != crc { return false; }
        book.parts.push(Part { key: book.names.len, length: len, offset: at, size: size, deleted: false });
        book.names.append(key);
        cursor = end;
    }
    return cursor == trailer;
}

fn detect_kind(book: const Book&) -> i64 {
    if index(book, "word/document.xml") >= 0 { return KIND_WORD; }
    if index(book, "xl/workbook.xml") >= 0 { return KIND_SPREADSHEET; }
    if index(book, "ppt/presentation.xml") >= 0 { return KIND_PRESENTATION; }
    return KIND_UNKNOWN;
}

fn kind_name(kind: i64) -> const u8[:] {
    if kind == KIND_WORD { return "word"; }
    if kind == KIND_SPREADSHEET { return "spreadsheet"; }
    if kind == KIND_PRESENTATION { return "presentation"; }
    return "unknown";
}

fn kind_for_path(path: const u8[:]) -> i64 {
    if ends_with(path, ".docx") || ends_with(path, ".DOCX") { return KIND_WORD; }
    if ends_with(path, ".xlsx") || ends_with(path, ".XLSX") { return KIND_SPREADSHEET; }
    if ends_with(path, ".pptx") || ends_with(path, ".PPTX") { return KIND_PRESENTATION; }
    return KIND_UNKNOWN;
}

fn add(pack: zip::Writer&, name: const u8[:], data: const u8[:]) -> bool {
    return data.len > 0 && pack.buf.len + data.len + name.len + 30 <= MAX_FILE && zip::writer_add_stored(pack, name, data);
}

fn override(key: const u8[:], kind: const u8[:]) -> u8[>..] {
    return str("<Override PartName=\"/", key, "\" ContentType=\"application/vnd.openxmlformats-officedocument.", kind, "+xml\"/>");
}

fn relation(id: i64, kind: const u8[:], target: const u8[:]) -> u8[>..] {
    return str("<Relationship Id=\"rId", id, "\" Type=\"", R, "/", kind, "\" Target=\"", target, "\"/>");
}

fn relations(list: const u8[:]) -> u8[>..] {
    return str(XML, "<Relationships xmlns=\"", REL, "\">", list, "</Relationships>");
}

fn finalize(pack: zip::Writer&, target: const u8[:], types: const u8[:], output: u8[>..]&) -> bool {
    let manifest = str(XML, "<Types xmlns=\"", SCHEMA, "package/2006/content-types\">",
        "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>",
        "<Default Extension=\"xml\" ContentType=\"application/xml\"/>",
        "<Default Extension=\"png\" ContentType=\"image/png\"/>", types, "</Types>");
    if !add(pack, "[Content_Types].xml", manifest) || !add(pack, "_rels/.rels", relations(relation(1, "officeDocument", target))) {
        return false;
    }
    zip::writer_finish(pack, output);
    return output.len <= MAX_FILE;
}
