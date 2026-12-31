// A page export is a new document. Never copy an xref, a trailer or a
// previous revision. Only the selected pages and their typed dependencies
// may allocate objects in the new number space.
namespace pdf;
import std;
import .pdf;
import .objects;
import .compressed_xref;

root struct PageExport {
    bytes: u8[>..] = [],
    offsets: i64[>..] = [],
    ids: i64[>..] = [],
}

// Unsupported keys can carry arbitrary object references or document-level
// behavior. Reject them, along with duplicate keys and escaped aliases.
fn export_keys(dict: const u8[:], allowed: const u8[:]) -> bool {
    if !starts_with(dict,"<<") || dict.len > 1048576 { return false; }
    var p = skip_ws(dict,2);
    while p < dict.len && dict[p] == '/' {
        let z = word_end(dict,p+1);
        let key = dict[p..z];
        if z-p > 128 || find(allowed,str(" ",key," ")[..]) < 0 { return false; }
        let a,b = dict_range(dict,key);
        if a <= 0 { return false; }
        p = skip_ws(dict,b);
    }
    return p+2 == dict.len && dict[p..] == ">>";
}

fn export_object(dest: PageExport&) -> i64 {
    let id = dest.offsets.len;
    if id >= PDF_MAX_OBJECTS || dest.bytes.len >= 134217728 { return -1; }
    dest.offsets.push(dest.bytes.len);
    format(dest.bytes,id," 0 obj\n");
    return id;
}

fn export_stream(doc: const PdfDocument&, id: i64, dest: PageExport&) -> i64 {
    if id <= 0 || id >= dest.ids.len { return -1; }
    if dest.ids[id] != 0 { return dest.ids[id]; }
    let raw = doc.source[..];
    let dict,end = get_dict(raw,doc.body[..],id);
    if !export_keys(dict," /Filter /Length ") { return -1; }
    let filter = field(dict,"/Filter");
    let filters = content_filters(filter);
    if filters < 0 { return -1; }
    let n,ok = parse_int(field(dict,"/Length"));
    var p = skip_ws(raw,end);
    if !ok || n < 0 || n > FLATE_DEFAULT_MAX_OUT || p+7 > raw.len || raw[p..p+6] != "stream" { return -1; }
    p += 6;
    if raw[p] == '\r' { p++; if p < raw.len && raw[p] == '\n' { p++; } }
    else if raw[p] == '\n' { p++; }
    else { return -1; }
    if p+n > raw.len { return -1; }
    let obj = export_object(dest);
    if obj < 0 { return -1; }
    dest.ids[id] = obj;
    format(dest.bytes,"<< /Length ",n);
    if filters == 1 { dest.bytes.append(" /Filter /FlateDecode"); }
    if filters == 2 { dest.bytes.append(" /Filter /ASCII85Decode"); }
    if filters == 3 { dest.bytes.append(" /Filter [/ASCII85Decode /FlateDecode]"); }
    format(dest.bytes," >>\nstream\n",raw[p..p+n],"\nendstream\nendobj\n");
    return obj;
}

fn export_font(doc: const PdfDocument&, id: i64, dest: PageExport&) -> i64 {
    if id <= 0 || id >= dest.ids.len || dest.ids[id] > 0 { return -1; }
    if dest.ids[id] < 0 { return -dest.ids[id]; }
    let font,_ = get_dict(doc.source[..],doc.body[..],id);
    if !export_keys(font," /Type /Subtype /BaseFont /Encoding ") ||
       field(font,"/Type") != "/Font" || field(font,"/Subtype") != "/Type1" { return -1; }
    let base = field(font,"/BaseFont");
    let enc = field(font,"/Encoding");
    if !starts_with(base,"/") || (enc.len > 0 && !starts_with(enc,"/")) { return -1; }
    let obj = export_object(dest);
    if obj < 0 { return -1; }
    dest.ids[id] = -obj;
    format(dest.bytes,"<< /Type /Font /Subtype /Type1 /BaseFont ",base);
    if enc.len > 0 { format(dest.bytes," /Encoding ",enc); }
    dest.bytes.append(" >>\nendobj\n");
    return obj;
}

fn export_resources(doc: const PdfDocument&, resources: const u8[:], dest: PageExport&, page: u8[>..]&) -> bool {
    if resources.len == 0 { page.append(" /Resources << >>"); return true; }
    if !export_keys(resources," /Font /XObject /ExtGState ") { return false; }
    let empty: const u8[:][2] = ["/XObject","/ExtGState"];
    for key in empty {
        let value = field(resources,key);
        if value.len > 0 && !export_keys(value,"") { return false; }
    }
    page.append(" /Resources << /Font <<");
    let fonts = field(resources,"/Font");
    if fonts.len > 0 {
        if !starts_with(fonts,"<<") || fonts.len > 16384 { return false; }
        var p = skip_ws(fonts,2);
        while p < fonts.len && fonts[p] == '/' {
            let z = word_end(fonts,p+1);
            let name = fonts[p..z];
            let a,b = dict_range(fonts,name);
            if a <= 0 { return false; }
            let id = export_font(doc,ref_id(fonts[a..b]),dest);
            if id <= 0 { return false; }
            format(page," ",name," ",id," 0 R");
            p = skip_ws(fonts,b);
        }
        if p+2 != fonts.len || fonts[p..] != ">>" { return false; }
    }
    page.append(" >> >>");
    return true;
}

// A literal string or flat array of numbers cannot import a hidden object.
fn export_note(doc: const PdfDocument&, id: i64, old: i64, page: i64, dest: PageExport&) -> i64 {
    let note,_ = get_dict(doc.source[..],doc.body[..],id);
    if !export_keys(note," /Type /Subtype /P /Rect /Contents /DA /C /F /NM /QuadPoints ") { return -1; }
    let parent = field(note,"/P");
    let subtype = field(note,"/Subtype");
    if (parent.len > 0 && ref_id(parent) != old) || (subtype != "/FreeText" && subtype != "/Highlight"
        && subtype != "/Underline" && subtype != "/StrikeOut") { return -1; }
    let obj = export_object(dest);
    if obj < 0 { return -1; }
    format(dest.bytes,"<< /Type /Annot /Subtype ",subtype," /P ",page," 0 R");
    let keys: const u8[:][7] = ["/Rect","/C","/Contents","/DA","/NM","/F","/QuadPoints"];
    for key in keys {
        let v = field(note,key);
        if v.len == 0 && key != "/Rect" { continue; }
        if key == "/Rect" || key == "/C" {
            var nums: f64[..4] = [];
            if !number_array(v,nums) || (key == "/Rect" && nums.len != 4) || find(v,"%") >= 0 { return -1; }
        } else if key == "/F" {
            let _,end = integer(v,0);
            if end != v.len { return -1; }
        } else if key == "/QuadPoints" {
            if !starts_with(v,"[") { return -1; }
            var p = skip_ws(v,1);
            var n = 0;
            while p < v.len-1 {
                let z = word_end(v,p);
                if z <= p { return -1; }
                let _,ok = pdf_parse_num(v[p..z]);
                if !ok { return -1; }
                n++; p = skip_ws(v,z);
            }
            if n == 0 || n%8 != 0 || find(v,"%") >= 0 { return -1; }
        } else if !starts_with(v,"(") && !(starts_with(v,"<") && !starts_with(v,"<<")) { return -1; }
        format(dest.bytes," ",key," ",v);
    }
    dest.bytes.append(" >>\nendobj\n");
    return obj;
}

fn export_leaf(doc: const PdfDocument&, tree: const u8[:], index: i64, obj: i64, dest: PageExport&) -> bool {
    let page = doc.pages[index];
    let original,_ = get_dict(doc.source[..],doc.body[..],page.object_id);
    if !export_keys(original," /Type /Parent /MediaBox /CropBox /Resources /Rotate /Contents /Annots ") { return false; }
    var leaf: u8[>..] = [];
    format(leaf,"<< /Type /Page /Parent 2 0 R /Rotate ",page.rotation_deg);
    let boxes: const u8[:][2] = ["/MediaBox","/CropBox"];
    for key in boxes {
        let direct = field(original,key);
        let box = if direct.len > 0 { direct } else { field(tree,key) };
        if box.len == 0 && key == "/CropBox" { continue; }
        var nums: f64[..4] = [];
        if !number_array(box,nums) || nums.len != 4 || find(box,"%") >= 0 { return false; }
        format(leaf," ",key," ",box);
    }
    // Writer stores the common font dictionary on the Pages node. A leaf
    // with its own Resources replaces, rather than extends, the inherited one.
    let local = field(original,"/Resources");
    let resources = if local.len > 0 { local } else { field(tree,"/Resources") };
    if !export_resources(doc,resources,dest,leaf) { return false; }
    var refs: i64[>..] = [];
    let contents = field(original,"/Contents");
    let single = ref_id(contents);
    if single > 0 { refs.push(single); }
    else if !ref_list(contents,refs) { return false; }
    leaf.append(" /Contents [");
    for id in refs {
        let next = export_stream(doc,id,dest);
        if next <= 0 { return false; }
        format(leaf,next," 0 R ");
    }
    leaf.append("] /Annots [");
    if !ref_list(field(original,"/Annots"),refs) { return false; }
    for id in refs {
        let note = export_note(doc,id,page.object_id,obj,dest);
        if note <= 0 { return false; }
        format(leaf,note," 0 R ");
    }
    dest.offsets[obj] = dest.bytes.len;
    format(dest.bytes,obj," 0 obj\n",leaf[..],"] >>\nendobj\n");
    return dest.bytes.len <= 134217728;
}

fn begin_export(count: i64, dest: PageExport&) {
    dest.offsets.resize(3+count,0);
    dest.bytes.append("%PDF-1.7\n");
    dest.offsets[1] = dest.bytes.len;
    dest.bytes.append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
    dest.offsets[2] = dest.bytes.len;
    format(dest.bytes,"2 0 obj\n<< /Type /Pages /Count ",count," /Kids [");
    for i in count { format(dest.bytes,i+3," 0 R "); }
    dest.bytes.append("] >>\nendobj\n");
}

// A new number map for each input prevents a resource ID in one document
// from binding a font or stream in the other.
fn append_export(doc: const PdfDocument&, first: i64, count: i64, slot: i64,
                 dest: PageExport&, indexes: const i64[:] = []) -> bool {
    if count == 0 { return true; }
    let root = ref_id(field(doc.source[doc.trailer_off..doc.trailer_end],"/Root"));
    let catalog,_ = get_dict(doc.source[..],doc.body[..],root);
    let tree,_ = get_dict(doc.source[..],doc.body[..],doc.tree_id);
    if !export_keys(catalog," /Type /Pages ") ||
       !export_keys(tree," /Type /Kids /Count /MediaBox /CropBox /Rotate /Resources ") { return false; }
    dest.ids.clear();
    dest.ids.resize(doc.body.len,0);
    for i in count {
        let index = if indexes.len > 0 { indexes[i] } else { first+i };
        if !export_leaf(doc,tree,index,slot+i+3,dest) { return false; }
    }
    return true;
}

fn finish_export(dest: PageExport&) -> bool {
    let trailer = str("<< /Root 1 0 R /Size ",dest.offsets.len," >>");
    return write_index(dest.bytes,dest.offsets[..],trailer[..]);
}

fn export_pages(doc: const PdfDocument&, first: i64, count: i64, out: u8[>..]&,
                indexes: const i64[:] = []) -> bool {
    if !doc.valid || !doc.insert_allowed || first < 0 || count <= 0 ||
       count > doc.pages.len || first > doc.pages.len-count { return false; }
    if indexes.len > 0 {
        if indexes.len != count || first != 0 { return false; }
        var used: bool[>..] = [];
        used.resize(doc.pages.len,false);
        for i in indexes {
            if i < 0 || i >= used.len || used[i] { return false; }
            used[i] = true;
        }
    }
    // The workspace clears dirty on save, but keeps its original byte source
    // for undo. Resolve current annotations, rotation and new pages once.
    var current: u8[>..] = [];
    var snapshot = PdfDocument { .. };
    if !write_revision(doc,current,true) || !open_bytes(current[..],snapshot) { return false; }
    var dest = PageExport { .. };
    begin_export(count,dest);
    if !append_export(snapshot,first,count,0,dest,indexes) || !finish_export(dest) { return false; }
    out.clear();
    out.append(dest.bytes[..]);
    return true;
}

// Build a standalone snapshot, including live local edits. The caller keeps
// this exact snapshot for redo, never an input path or its old revisions.
fn merge_pages(doc: const PdfDocument&, index: i64, raw: const u8[:], out: u8[>..]&) -> bool {
    if !doc.valid || !doc.insert_allowed || index < 0 || index > doc.pages.len ||
       doc.evidence.len > 0 || doc.form_fields.len > 0 { return false; }
    var incoming = PdfDocument { .. };
    if !open_bytes(raw,incoming) || !incoming.insert_allowed { return false; }
    let count = doc.pages.len+incoming.pages.len;
    if count > 4096 { return false; }
    var current: u8[>..] = [];
    var snapshot = PdfDocument { .. };
    if !write_revision(doc,current,true) || !open_bytes(current[..],snapshot) { return false; }
    var dest = PageExport { .. };
    begin_export(count,dest);
    if !append_export(snapshot,0,index,0,dest) ||
       !append_export(incoming,0,incoming.pages.len,index,dest) ||
       !append_export(snapshot,index,doc.pages.len-index,index+incoming.pages.len,dest) ||
       !finish_export(dest) { return false; }
    var check = PdfDocument { .. };
    if !open_bytes(dest.bytes[..],check) || check.pages.len != count { return false; }
    out.clear();
    out.append(dest.bytes[..]);
    return true;
}
