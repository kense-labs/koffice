// BIFF8 LABEL and NUMBER edits keep the existing record sizes, stream chain,
// sheet offsets and formatting indices. Unsupported record layouts fail closed.
namespace xls;
import std;
import binary;
import encoding.xml;
import text.unicode;
import koffice_formula;
import koffice_xlsx;
import .text_files;

const END: i64 = 4294967294;
const NUMBER: i64 = 0x0203;
const LABEL: i64 = 0x0204;

fn contiguous(fat: const u8[:], start: i64, bytes: i64, unit: i64, capacity: i64) -> bool {
    let count = (bytes+unit-1)/unit;
    if count <= 0 || start < 0 || start+count > capacity || start+count > fat.len/4 { return false; }
    for i in count {
        let next: i64 = binary::u32le(fat,(start+i)*4);
        if next != (if i+1 == count { END } else { start+i+1 }) { return false; }
    }
    return true;
}

fn overlaps(start: i64, size: i64, sector: i64) -> bool {
    return start <= sector && sector < start+(size+511)/512;
}

// Compact v3 compound documents with one directory sector and one FAT.
// Only contiguous streams can be patched by absolute file offsets.
fn workbook(raw: const u8[:]) -> i64,i64 {
    if raw.len < 1536 || raw.len % 512 != 0 || raw.len > 129*512 ||
        raw[..8] != "\xD0\xCF\x11\xE0\xA1\xB1\x1A\xE1" ||
        binary::u16le(raw,26) != 3 || binary::u16le(raw,28) != 65534 ||
        binary::u16le(raw,30) != 9 || binary::u16le(raw,32) != 6 ||
        binary::u32le(raw,44) != 1 || binary::u32le(raw,56) != 4096 ||
        binary::u32le(raw,72) != 0 { return 0,0; }
    let sectors = raw.len/512-1;
    let fat_id: i64 = binary::u32le(raw,76);
    let dir_id: i64 = binary::u32le(raw,48);
    if fat_id >= sectors || dir_id >= sectors { return 0,0; }
    let fat = raw[(fat_id+1)*512..(fat_id+2)*512];
    if binary::u32le(fat,fat_id*4) != 4294967293 || binary::u32le(fat,dir_id*4) != END { return 0,0; }
    let dir = raw[(dir_id+1)*512..(dir_id+2)*512];
    if dir[66] != 5 { return 0,0; }
    var at: i64 = 0;
    for i in 3 {
        let p = (i+1)*128;
        if dir[p+66] == 0 { continue; }
        if dir[p+66] != 2 || binary::u16le(dir,p+64) > 64 { return 0,0; }
        if binary::u16le(dir,p+64) == 18 && dir[p..p+18] == "W\x00o\x00r\x00k\x00b\x00o\x00o\x00k\x00\x00\x00" {
            if at != 0 { return 0,0; }
            at = p;
        }
    }
    if at == 0 || binary::u64le(dir,at+120) > 65536 { return 0,0; }
    let size: i64 = binary::u32le(dir,at+120);
    let start: i64 = binary::u32le(dir,at+116);
    let root: i64 = binary::u32le(dir,116);
    let mini: i64 = binary::u32le(raw,60);
    let mini_count: i64 = binary::u32le(raw,64);
    if binary::u64le(dir,120) > 65536 || mini_count > 1 { return 0,0; }
    let storage: i64 = binary::u32le(dir,120);
    if storage > 0 && (!contiguous(fat,root,storage,512,sectors) ||
        overlaps(root,storage,dir_id) || overlaps(root,storage,mini)) { return 0,0; }
    if mini_count == 1 && (mini >= sectors || mini == dir_id || binary::u32le(fat,4*mini) != END) { return 0,0; }
    for i in 3 {
        let p = (i+1)*128;
        if p == at || dir[p+66] == 0 { continue; }
        let other: i64 = binary::u32le(dir,p+116);
        let n: i64 = binary::u32le(dir,p+120);
        if binary::u64le(dir,p+120) > 65536 { return 0,0; }
        if (n < 4096) == (size < 4096) {
            let unit = if n < 4096 { 64 } else { 512 };
            if other*unit < start*unit+size && start*unit < other*unit+n { return 0,0; }
        }
    }
    if size >= 4096 {
        if !contiguous(fat,start,size,512,sectors) || overlaps(start,size,dir_id) ||
           overlaps(start,size,mini) || (root < start+(size+511)/512 &&
           start < root+(storage+511)/512 && storage > 0) { return 0,0; }
        return (start+1)*512,size;
    }
    if mini_count != 1 || !contiguous(raw[(mini+1)*512..(mini+2)*512],start,size,64,storage/64) { return 0,0; }
    return (root+1)*512+start*64,size;
}

fn decode(data: const u8[:], count: i64, out: u8[>..]&) -> bool {
    if data.len == 0 || data[0] > 1 { return false; }
    let width: i64 = 1 + data[0];
    if count*width+1 != data.len { return false; }
    out.clear();
    for i in count {
        let cp: u32 = if width == 1 { data[i+1] } else { binary::u16le(data,1+2*i) };
        if !xml::push_utf8_cp(cp,out) { return false; }
    }
    return true;
}

fn load(raw: const u8[:], fields: text_files::Field[>..]&, sheet: xlsx::SpreadsheetModel&,
    calc: formula::Workbook&) -> bool {
    let offset,size = workbook(raw);
    if size == 0 { return false; }
    let src = raw[offset..offset+size];
    fields.clear();
    xlsx::model_init(sheet,calc);
    calc.hash_keys.clear();
    calc.hash_vals.clear();
    calc.named_ranges.clear();
    var pos: i64 = 0;
    var page: i64 = -1;
    var globals_done = false;
    var text: u8[>..] = [];
    while pos+4 <= size {
        let id: i64 = binary::u16le(src,pos);
        let n: i64 = binary::u16le(src,pos+2);
        if pos+4+n > size { return false; }
        let data = src[pos+4..pos+4+n];
        if pos == 0 || pos == page {
            if (pos > 0 && !globals_done) || id != 0x0809 || n != 16 || binary::u16le(data,0) != 1536 ||
                binary::u16le(data,2) != (if pos == 0 { 5 } else { 16 }) { return false; }
        } else if id == 0x000A {
            if n != 0 { return false; }
            if globals_done { return pos+4 == size && fields.len > 0; }
            if pos+4 != page { return false; }
            globals_done = true;
        } else if id == 0x0085 {
            if page != -1 || n < 8 || binary::u16le(data,4) != 0 ||
               !decode(data[7..],data[6],text) || !xlsx::is_valid_sheet_name(text[..]) || contains(text[..],'\n') { return false; }
            page = binary::u32le(data,0);
            if page <= pos+n+4 || page >= size { return false; }
            calc.sheet_names.clear();
            calc.sheet_names.append(text[..]);
        } else if id == 0x0012 || id == 0x0019 {
            if n != 2 || binary::u16le(data,0) != 0 { return false; }
        } else if id == NUMBER || id == LABEL {
            if !globals_done || n < 9 { return false; }
            let row: i64 = binary::u16le(data,0);
            let col: i64 = binary::u16le(data,2);
            if col > 255 || formula::find_cell(calc,0,row,col) >= 0 { return false; }
            if id == NUMBER {
                if n != 14 { return false; }
                let v = binary::f64_of_bits(binary::u64le(data,6));
                if !is_finite(v) || !formula::set_cell_value(calc,0,row,col,formula::val_num(v)) { return false; }
            } else if !decode(data[8..],binary::u16le(data,6),text) ||
                !formula::set_cell_value(calc,0,row,col,formula::val_text(text[..])) { return false; }
            fields.push(text_files::Field { row: row, col: col, start: offset+pos, end: offset+pos+n+4 });
        } else if !metadata(id) { return false; }
        pos += n+4;
    }
    return false;
}

// Accept workbook and worksheet metadata only. All other value records,
// including formula, shared-string and continuation records, are unsupported.
fn metadata(id: i64) -> bool {
    return id == 0xE1 || id == 0xC1 || id == 0xE2 || id == 0x5C || id == 0x42 ||
        id == 0x161 || id == 0x1C0 || id == 0x13D || id == 0x9C || id == 0x13 ||
        id == 0x1AF || id == 0x1BC || id == 0x3D || id == 0x40 || id == 0x8D ||
        id == 0x22 || id == 0xE || id == 0x1B7 || id == 0xDA || id == 0x31 ||
        id == 0x41E || id == 0xE0 || id == 0x160 || id == 0x8C || id == 0xEB ||
        id == 0xFC || id == 0xD || id == 0xC || id == 0xF || id == 0x11 ||
        id == 0x10 || id == 0x5F || id == 0x2A || id == 0x2B || id == 0x82 ||
        id == 0x80 || id == 0x83 || id == 0x84 || id == 0x200 || id == 0xEC ||
        id == 0x23E || id == 0x1BA || id == 0x867 || id == 0x868 || id == 0x208 ||
        id == 0x7D || id == 0xA1 || id == 0x225 || id == 0x55 || id == 0xFF;
}

fn change(raw: const u8[:], fields: const text_files::Field[:], row: i64, col: i64,
    text: const u8[:], numeric: bool, out: u8[>..]&) -> bool {
    for f in fields {
        if f.row != row || f.col != col { continue; }
        let number = binary::u16le(raw,f.start) == NUMBER;
        if number {
            let value,ok = formula::parse_f64_strict(text);
            if !ok { return false; }
            out.append(raw[..f.start+10]);
            binary::write_f64le(out,value);
        } else {
            if numeric || text.len > formula::MAX_TEXT_BYTES { return false; }
            let wide = raw[f.start+12] == 1;
            out.append(raw[..f.start+13]);
            var pos: i64 = 0;
            while pos < text.len {
                var cp: u32 = 0;
                var width: i64 = 0;
                if !unicode::decode_rune(text,pos,cp,width) || cp > 65535 || (!wide && cp > 255) { return false; }
                if wide { binary::write_u16le(out,cp as u16); }
                else { out.push(cp as u8); }
                pos += width;
            }
        }
        if out.len != f.end { return false; }
        out.append(raw[f.end..]);
        return true;
    }
    return false;
}
