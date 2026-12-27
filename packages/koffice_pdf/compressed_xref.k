// Resolve a full PDF 1.5 xref stream and its referenced object streams.
// The appended classic revision materializes object-stream entries without
// touching the source bytes or rewriting page content / resources.
namespace pdf;
import std;
import math;
import .objects;
import .flate;

fn write_index(out: u8[>..]&, offsets: const i64[:], trailer: const u8[:]) -> bool {
    let xref = out.len;
    format(out,"xref\n0 ",offsets.len,"\n0000000000 65535 f \n");
    for i in offsets.len {
        if i == 0 { continue; }
        let digits = str(offsets[i]);
        if offsets[i] <= 0 || digits.len > 10 { return false; }
        for _ in (10-digits.len) { out.push('0'); }
        out.append(digits[..]); out.append(" 00000 n \n");
    }
    format(out,"trailer\n",trailer,"\nstartxref\n",xref,"\n%%EOF\n");
    return out.len <= 134217728;
}

fn stream_header(raw: const u8[:], off: i64, id: i64, typ: const u8[:]) -> const u8[:],i64,i64 {
    let obj, p = integer(raw,off);
    let ver, q = integer(raw,p);
    let head = skip_ws(raw,q);
    if obj != id || ver != 0 || head < 0 || head+3 > raw.len || raw[head..head+3] != "obj" { return "",0,0; }
    let a = skip_ws(raw,head+3);
    let z = value_end(raw,a,0);
    if z <= a { return "",0,0; }
    let dict = raw[a..z];
    let params,_ = dict_range(dict,"/DecodeParms");
    if field(dict,"/Type") != typ || params != 0 { return "",0,0; }
    let n, end = integer(field(dict,"/Length"),0);
    if n <= 0 || end != field(dict,"/Length").len || n > FLATE_DEFAULT_MAX_OUT { return "",0,0; }
    var start = skip_ws(raw,z);
    if start+7 > raw.len || raw[start..start+6] != "stream" { return "",0,0; }
    start += 6;
    if raw[start] == '\r' { start++; }
    if start >= raw.len || raw[start] != '\n' { return "",0,0; }
    start++;
    if start+n > raw.len { return "",0,0; }
    let tail = skip_ws(raw,start+n);
    if tail+9 > raw.len || raw[tail..tail+9] != "endstream" { return "",0,0; }
    return dict,start,n;
}

fn stream_dict(raw: const u8[:], off: i64, id: i64, typ: const u8[:],
               data: u8[>..]&) -> const u8[:] {
    let dict,start,n = stream_header(raw,off,id,typ);
    if dict.len == 0 { return ""; }
    let filter = field(dict,"/Filter");
    data.clear();
    if filter == "/FlateDecode" {
        if !inflate_zlib(raw[start..start+n],FLATE_DEFAULT_MAX_OUT,data) { return ""; }
    } else if filter.len == 0 { data.append(raw[start..start+n]); }
    else { return ""; }
    return dict;
}

fn column(data: const u8[:], p: i64, width: i64) -> i64 {
    var result = 0;
    for i in width { result = result * 256 + data[p+i]; }
    return result;
}

fn expand_object_stream(raw: const u8[:], stream: i64, offsets: i64[>..]&,
                        owners: const i64[:], slots: const i64[:], out: u8[>..]&) -> bool {
    var data: u8[>..] = [];
    let dict = stream_dict(raw,offsets[stream],stream,"/ObjStm",data);
    let n, _ = integer(field(dict,"/N"),0);
    let first, _ = integer(field(dict,"/First"),0);
    if n < 1 || n >= offsets.len || first < 0 || first >= data.len || out.len + data.len > 134217728 { return false; }
    var p = 0;
    var prev_end = first;
    for i in n {
        let id, q = integer(data[..first],p);
        let off, z = integer(data[..first],q);
        if id <= 0 || id >= owners.len || owners[id] != stream || slots[id] != i ||
           offsets[id] != 0 || off < 0 || first+off < prev_end { return false; }
        p = z;
        let a = skip_ws(data[..],first+off);
        let e = value_end(data[..],a,0);
        if e <= a { return false; }
        offsets[id] = out.len;
        format(out,id," 0 obj\n",data[a..e],"\nendobj\n");
        prev_end = e;
    }
    return skip_ws(data[..first],p) == first;
}

// A classic /Prev chain cannot reliably point into a stream in CoreGraphics.
// Keep the original xref kind, emitting a complete generation-zero revision.
fn write_stream_index(out: u8[>..]&, offsets: const i64[:], trailer: const u8[:]) -> bool {
    let id = offsets.len;
    let size = id+1;
    let pos = out.len;
    if size > PDF_MAX_OBJECTS || pos+size*7 > 134217728 { return false; }
    var header: u8[>..] = [];
    if !replace_value(trailer,"/Size",str(size),header) { return false; }
    format(out,id," 0 obj\n",header[..header.len-2]," /Type /XRef /W [1 4 2] /Index [0 ",size,
        "] /Length ",size*7," >>\nstream\n");
    out.append("\x00\x00\x00\x00\x00\xFF\xFF");
    for i in id {
        let off = if i+1 == id { pos } else { offsets[i+1] };
        if off <= 0 || off > pos { return false; }
        out.push(1);
        for j in 4 { out.push(((off >> (24-8*j)) & 255) as! u8); }
        out.push(0); out.push(0);
    }
    format(out,"\nendstream\nendobj\nstartxref\n",pos,"\n%%EOF\n");
    return out.len <= 134217728;
}

// The active index and all retained headers must describe complete tables.
// An older stream may use different widths and compression than its successor.
fn full_xref_count(dict: const u8[:], id: i64, widths: f64[..4]&) -> i64 {
    let size = field(dict,"/Size");
    let count,end = integer(size,0);
    if end != size.len || count < 3 || count > PDF_MAX_OBJECTS || id >= count { return 0; }
    let root = ref_id(field(dict,"/Root"));
    if root <= 0 || root >= count { return 0; }
    let encrypted,_ = dict_range(dict,"/Encrypt");
    let previous,_ = dict_range(dict,"/Prev");
    let hybrid,_ = dict_range(dict,"/XRefStm");
    if encrypted != 0 || hybrid != 0 || previous < 0 || (previous > 0 && id != count-1) { return 0; }
    let filter,_ = dict_range(dict,"/Filter");
    if filter < 0 || (filter > 0 && (previous > 0 || field(dict,"/Filter") != "/FlateDecode")) { return 0; }
    if !number_array(field(dict,"/W"),widths) || widths.len != 3 { return 0; }
    for w in widths { if w < 0.0 || w > 4.0 || w != trunc(w) { return 0; } }
    if widths[0] < 1.0 || widths[1] < 1.0 { return 0; }
    let a,z = dict_range(dict,"/Index");
    if a < 0 { return 0; }
    if a > 0 {
        var index: f64[..4] = [];
        if !number_array(dict[a..z],index) || index.len != 2 || index[0] != 0.0 || index[1] != count { return 0; }
    }
    if previous > 0 && (a == 0 || widths[0] != 1.0 || widths[1] != 4.0 || widths[2] != 2.0) { return 0; }
    return count;
}

// Each prior header belongs to a disjoint prefix. Validate its framing and
// declared layout without repeatedly inflating superseded object tables.
fn valid_stream_history(raw: const u8[:], pos: i64, dict: const u8[:], offsets: const i64[:]) -> bool {
    var head = dict;
    var limit = pos;
    var current = offsets.len-1;
    let root = field(dict,"/Root");
    while true {
        let prev = field(head,"/Prev");
        if prev.len == 0 { return true; }
        let prior,e = integer(prev,0);
        if prior <= 0 || prior >= limit || e != prev.len { return false; }
        let id,_ = integer(raw,prior);
        if id <= 0 || id >= current || offsets[id] != prior { return false; }
        let earlier,start,n = stream_header(raw[..limit],prior,id,"/XRef");
        var widths: f64[..4] = [];
        let count = full_xref_count(earlier,id,widths);
        if count <= 0 || count > current || field(earlier,"/Root") != root { return false; }
        if field(earlier,"/Filter").len == 0 && (widths[0]+widths[1]+widths[2]) as i64 * count != n { return false; }
        let end = skip_ws(raw[..limit],start+n);
        let obj = skip_ws(raw[..limit],end+9);
        if obj+6 >= limit || raw[obj..obj+6] != "endobj" { return false; }
        let marker = skip_ws(raw[..limit],obj+6);
        if marker+9 >= limit || raw[marker..marker+9] != "startxref" { return false; }
        let target,tail = integer(raw[..limit],marker+9);
        if target != prior { return false; }
        let eof = trim(raw[tail..limit]);
        if !starts_with(eof,"%%EOF") || (eof.len > 5 && !is_pdf_ws(eof[5])) { return false; }
        head = earlier;
        current = id;
        limit = prior;
    }
    return false;
}

fn expand_xref(raw: const u8[:], pos: i64, out: u8[>..]&) -> bool {
    let xref_id, _ = integer(raw,pos);
    if xref_id <= 0 { return false; }
    var data: u8[>..] = [];
    let dict = stream_dict(raw,pos,xref_id,"/XRef",data);
    var widths: f64[..4] = [];
    let count = full_xref_count(dict,xref_id,widths);
    if count <= 0 { return false; }
    let previous,_ = dict_range(dict,"/Prev");
    let root = field(dict,"/Root");
    let w0 = widths[0] as i64;
    let w1 = widths[1] as i64;
    let w2 = widths[2] as i64;
    let stride = w0+w1+w2;
    if stride*count != data.len { return false; }
    var offsets: i64[>..] = [];
    var owners: i64[>..] = [];
    var slots: i64[>..] = [];
    for i in count {
        let p = i*stride;
        let kind = column(data[..],p,w0);
        let a = column(data[..],p+w0,w1);
        let b = column(data[..],p+w0+w1,w2);
        if i == 0 {
            if kind != 0 { return false; }
        } else if kind == 1 {
            if b != 0 || a >= raw.len || a <= 0 { return false; }
        } else if kind == 2 {
            if a <= 0 || a >= count || previous != 0 { return false; }
        } else { return false; }
        offsets.push(if kind == 1 { a } else { 0 });
        owners.push(if kind == 2 { a } else { 0 });
        slots.push(b);
    }
    if offsets[xref_id] != pos || !valid_stream_history(raw,pos,dict,offsets[..]) { return false; }
    out.append(raw);
    out.push('\n');
    for i in count {
        let parent = owners[i];
        if parent > 0 && offsets[i] == 0 {
            if owners[parent] != 0 || !expand_object_stream(raw,parent,offsets,owners[..],slots[..],out) { return false; }
            if offsets[i] == 0 { return false; }
        }
    }
    var trailer: u8[>..] = [];
    format(trailer,"<< /Size ",count," /Root ",root," /Prev ",pos);
    let info = field(dict,"/Info");
    let id = field(dict,"/ID");
    if info.len > 0 { format(trailer," /Info ",info); }
    if id.len > 0 { format(trailer," /ID ",id); }
    trailer.append(" >>");
    return write_index(out,offsets[..],trailer[..]);
}
