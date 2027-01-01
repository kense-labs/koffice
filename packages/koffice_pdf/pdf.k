// Pure K PDF Inspector, Search Engine, AcroForm Store, 5-Tool Annotation Engine
// with Undo/Redo, Page Organizer (Rotate/Reorder/Insert/Delete/Export), and Evidence Overlay.
// Rendering and file operations run exclusively in K.
namespace pdf;
import std;
import math;
import koffice_policy;
import .flate;
import .objects;
import .compressed_xref;
import .cmap;
import .vector_render;

const TOOL_SELECT: i64 = 0;
const TOOL_HIGHLIGHT: i64 = 1;
const TOOL_UNDERLINE: i64 = 2;
const TOOL_STRIKEOUT: i64 = 3;
const TOOL_INK: i64 = 4;
const TOOL_FREETEXT: i64 = 5;
const TOOL_STAMP: i64 = 6;

const FIT_ACTUAL: i64 = 0; // 100%
const FIT_PAGE: i64 = 1;
const FIT_WIDTH: i64 = 2;

struct PdfPage {
    object_id: i64 = 0,
    left: f64 = 0.0,
    bottom: f64 = 0.0,
    orig_index: i64 = 0,
    width_pt: i64 = 595,
    height_pt: i64 = 842,
    rotation_deg: i64 = 0, // 0, 90, 180, 270
    text_off: i64 = 0,
    text_len: i64 = 0,
}

struct PdfSearchHit {
    page_index: i64 = 0,
    offset: i64 = 0,
    length: i64 = 0,
}

struct FormField {
    name: u8[..64] = "",
    value: u8[..256] = "",
}

struct PdfAnnotation {
    object_id: i64 = 0,
    id: i64 = 0,
    page_index: i64 = 0,
    kind: i64 = TOOL_HIGHLIGHT,
    x: f64 = 0.1,
    y: f64 = 0.1,
    w: f64 = 0.3,
    h: f64 = 0.04,
    color_rgb: u32 = 0xFFE566,
    opacity_pct: i64 = 40,
    stroke_px: i64 = 2,
    text: u8[..256] = "",
    deleted: bool = false,
    text_changed: bool = false,
    placeholder: bool = false,
}

struct EvidenceRegion {
    id: u8[..64] = "",
    page_index: i64 = 0,
    x_norm: f64 = 0.0,
    y_norm: f64 = 0.0,
    w_norm: f64 = 0.0,
    h_norm: f64 = 0.0,
    label: u8[..128] = "",
    active: bool = false,
}

struct AnnoOp {
    is_add: bool = true,
    anno_index: i64 = 0,
    is_text: bool = false,
    old_text: u8[..256] = "",
    new_text: u8[..256] = "",
}

struct PdfOutlineItem {
    title: u8[..128] = "",
    page_index: i64 = 0,
    depth: i64 = 0,
}

struct PdfImageEntry {
    width: i64 = 0,
    height: i64 = 0,
    comps: i64 = 3,
    is_jpeg: bool = false,
    data_off: i64 = 0,
    data_len: i64 = 0,
}

struct PdfLink {
    page_index: i64 = 0,
    x: f64 = 0.0,
    y: f64 = 0.0,
    w: f64 = 0.0,
    h: f64 = 0.0,
    dest_page: i64 = -1,
    uri: u8[..128] = "",
}

struct PdfWidget {
    page_index: i64 = 0,
    x: f64 = 0.0,
    y: f64 = 0.0,
    w: f64 = 0.0,
    h: f64 = 0.0,
    is_checkbox: bool = false,
    checked: bool = false,
    name: u8[..64] = "",
    value: u8[..128] = "",
}

root struct PdfDocument {
    source: u8[>..] = [],
    source_size: i64 = 0,
    body: i64[>..] = [],
    offsets: i64[>..] = [],
    tree_id: i64 = 0,
    xref: i64 = 0,
    trailer_off: i64 = 0,
    trailer_end: i64 = 0,
    valid: bool = false,
    insert_allowed: bool = false,
    order_allowed: bool = false,
    version_minor: i64 = 4,
    active_page: i64 = 0,
    zoom_pct: i64 = 100,
    fit_mode: i64 = FIT_PAGE,
    active_tool: i64 = TOOL_SELECT,
    nav_open: bool = true,
    next_anno_id: i64 = 1,
    dirty: bool = false,
    pages: PdfPage[>..] = [],
    text_pool: u8[>..] = [],
    form_fields: FormField[>..] = [],
    annotations: PdfAnnotation[>..] = [],
    evidence: EvidenceRegion[>..] = [],
    outlines: PdfOutlineItem[>..] = [],
    images: PdfImageEntry[>..] = [],
    image_pool: u8[>..] = [],
    links: PdfLink[>..] = [],
    widgets: PdfWidget[>..] = [],
    draw_cmds: PdfDrawCmd[>..] = [],
    cmd_text_pool: u8[>..] = [],
    flate_streams_decoded: i64 = 0,
    undo_ops: AnnoOp[..64] = [],
    redo_ops: AnnoOp[..64] = [],
}

fn resolve_dict(raw: const u8[:], offsets: const i64[:], raw_val: const u8[:]) -> const u8[:] {
    let s = trim(raw_val);
    if s.len >= 2 && s[0] == '<' && s[1] == '<' { return s; }
    let id = ref_id(s);
    if id > 0 {
        let d, end = get_dict(raw, offsets, id);
        if end >= 0 { return d; }
    }
    return "";
}

fn load_image_xobject(raw: const u8[:], id: i64, doc: PdfDocument&) -> i64 {
    if doc.images.len >= 64 || doc.image_pool.len > 33554432 { return -1; }
    let dict, end = get_dict(raw, doc.body[..], id);
    if end < 0 || field(dict, "/Subtype") != "/Image" { return -1; }
    let w, okw = parse_int(field(dict, "/Width"));
    let h, okh = parse_int(field(dict, "/Height"));
    if !okw || !okh || w < 1 || h < 1 || w > 4096 || h > 4096 { return -1; }
    let n, okn = parse_int(field(dict, "/Length"));
    var p = skip_ws(raw, end);
    if !okn || n < 1 || n > 16777216 || p + 7 > raw.len || raw[p..p + 6] != "stream" { return -1; }
    p += 6;
    if raw[p] == '\r' { p++; if p < raw.len && raw[p] == '\n' { p++; } }
    else if raw[p] == '\n' { p++; }
    else { return -1; }
    if p + n > raw.len { return -1; }
    let bytes = raw[p..p + n];
    let filter = trim(field(dict, "/Filter"));
    let cs = trim(field(dict, "/ColorSpace"));
    let comps = if cs == "/DeviceGray" { 1 } else if cs == "/DeviceCMYK" { 4 } else { 3 };
    let off = doc.image_pool.len;
    if filter == "/DCTDecode" || find(filter, "/DCTDecode") >= 0 {
        doc.image_pool.append(bytes);
        doc.images.push(PdfImageEntry { width: w, height: h, comps: comps, is_jpeg: true, data_off: off, data_len: bytes.len });
        return doc.images.len - 1;
    }
    if filter == "/FlateDecode" || find(filter, "/FlateDecode") >= 0 {
        var inflated: u8[>..] = [];
        if !inflate_zlib(bytes, 16777216, inflated) { return -1; }
        doc.image_pool.append(inflated[..]);
        doc.images.push(PdfImageEntry { width: w, height: h, comps: comps, is_jpeg: false, data_off: off, data_len: inflated.len });
        return doc.images.len - 1;
    }
    if filter.len == 0 {
        doc.image_pool.append(bytes);
        doc.images.push(PdfImageEntry { width: w, height: h, comps: comps, is_jpeg: false, data_off: off, data_len: bytes.len });
        return doc.images.len - 1;
    }
    return -1;
}

fn read_page_xobjects(raw: const u8[:], page_dict: const u8[:], doc: PdfDocument&, out: PdfXObjectRef[>..]&) {
    let res = resolve_dict(raw, doc.body[..], field(page_dict, "/Resources"));
    if res.len == 0 { return; }
    let xdict = resolve_dict(raw, doc.body[..], field(res, "/XObject"));
    if xdict.len < 4 { return; }
    var i = 2;
    while i < xdict.len - 2 && out.len < 32 {
        while i < xdict.len && is_pdf_ws(xdict[i]) { i++; }
        if i >= xdict.len - 2 || xdict[i] != '/' { break; }
        let n0 = i + 1;
        i++;
        while i < xdict.len && !is_pdf_ws(xdict[i]) && !is_pdf_delim(xdict[i]) { i++; }
        let name = xdict[n0..min(i, n0 + 32)];
        let oid, next_i = reference(xdict, i);
        if oid > 0 && next_i > i {
            let img_idx = load_image_xobject(raw, oid, doc);
            if img_idx >= 0 {
                var xo = PdfXObjectRef { image_index: img_idx, .. };
                xo.name.append(name);
                out.push(xo);
            }
            i = next_i;
        } else {
            break;
        }
    }
}

fn read_page_fonts(raw: const u8[:], page_dict: const u8[:], doc: const PdfDocument&,
                   fonts: FontCMap[>..]&, entries: CMapEntry[>..]&, utf8_pool: u8[>..]&) {
    let res = resolve_dict(raw, doc.body[..], field(page_dict, "/Resources"));
    if res.len == 0 { return; }
    let fdict = resolve_dict(raw, doc.body[..], field(res, "/Font"));
    if fdict.len < 4 { return; }
    var i = 2;
    var inflated: u8[>..] = [];
    while i < fdict.len - 2 && fonts.len < 32 {
        while i < fdict.len && is_pdf_ws(fdict[i]) { i++; }
        if i >= fdict.len - 2 || fdict[i] != '/' { break; }
        let n0 = i + 1;
        i++;
        while i < fdict.len && !is_pdf_ws(fdict[i]) && !is_pdf_delim(fdict[i]) { i++; }
        let fname = fdict[n0..min(i, n0 + 32)];
        let oid, next_i = reference(fdict, i);
        if oid <= 0 || next_i <= i { break; }
        i = next_i;
        let fd, fd_end = get_dict(raw, doc.body[..], oid);
        if fd_end < 0 { continue; }
        let base = field(fd, "/BaseFont");
        let is_bold = find(base, "Bold") >= 0 || find(base, "BOLD") >= 0 || find(base, "Heavy") >= 0 || find(base, "Black") >= 0 || find(base, "Semibold") >= 0;
        let tu_id = ref_id(field(fd, "/ToUnicode"));
        if tu_id > 0 {
            let td, tend = get_dict(raw, doc.body[..], tu_id);
            let n, okn = parse_int(field(td, "/Length"));
            var p = skip_ws(raw, tend);
            if tend >= 0 && okn && n > 0 && n <= FLATE_DEFAULT_MAX_OUT && p + 7 <= raw.len && raw[p..p + 6] == "stream" {
                p += 6;
                if raw[p] == '\r' { p++; if p < raw.len && raw[p] == '\n' { p++; } }
                else if raw[p] == '\n' { p++; }
                if p + n <= raw.len {
                    let sbytes = raw[p..p + n];
                    let flt = field(td, "/Filter");
                    if flt == "/FlateDecode" {
                        inflated.clear();
                        if inflate_zlib(sbytes, FLATE_DEFAULT_MAX_OUT, inflated) {
                            parse_tounicode_cmap(inflated[..], fname, is_bold, fonts, entries, utf8_pool);
                            continue;
                        }
                    } else if flt.len == 0 {
                        parse_tounicode_cmap(sbytes, fname, is_bold, fonts, entries, utf8_pool);
                        continue;
                    }
                }
            }
        }
        var fm = FontCMap { is_bold: is_bold, has_cmap: false, .. };
        fm.name.append(fname);
        fonts.push(fm);
    }
}

// Resolve page contents through /Kids and /Contents. No scan through raw
// stream bytes, which can contain images, fonts or even literal /Page tokens.
// Standard PDF stream filters, applied in array order. Reject extra filters
// and arbitrary PDF syntax before exporting a stream to a new document.
fn content_filters(filter: const u8[:]) -> i64 {
    if filter.len == 0 { return 0; }
    if filter == "/FlateDecode" { return 1; }
    if filter == "/ASCII85Decode" { return 2; }
    if filter.len < 2 || filter[0] != '[' || filter[filter.len-1] != ']' { return -1; }
    var flags = 0;
    var pos = skip_ws(filter,1);
    while pos < filter.len-1 {
        if filter[pos] != '/' { return -1; }
        let end = word_end(filter,pos+1);
        let name = filter[pos..end];
        if name == "/ASCII85Decode" && flags == 0 { flags = 2; }
        else if name == "/FlateDecode" && (flags & 1) == 0 { flags += 1; }
        else { return -1; }
        pos = skip_ws(filter,end);
    }
    if pos != filter.len-1 || flags == 0 { return -1; }
    return flags;
}

fn ascii85_decode(src: const u8[:], limit: i64, out: u8[>..]&) -> bool {
    out.clear();
    var value: i64 = 0;
    var digits = 0;
    for i in src.len {
        let ch = src[i];
        if is_pdf_ws(ch) { continue; }
        if ch == 'z' {
            if digits != 0 || out.len+4 > limit { return false; }
            out.resize(out.len+4,0);
            continue;
        }
        let last = ch == '~';
        if last {
            if i+1 >= src.len || src[i+1] != '>' || digits == 1 { return false; }
            for tail in src[i+2..] { if !is_pdf_ws(tail) { return false; } }
            if digits == 0 { return true; }
            for j in 5-digits { value = value*85+84; }
        } else {
            if ch < '!' || ch > 'u' { return false; }
            value = value*85 + ch - 33;
            digits++;
            if digits < 5 { continue; }
        }
        if value > 4294967295 || out.len+digits-1 > limit { return false; }
        for j in digits-1 { out.push(((value >> (24-8*j)) & 255) as! u8); }
        if last { return true; }
        value = 0;
        digits = 0;
    }
    return false;
}

fn read_contents(raw: const u8[:], ids: const i64[:], doc: PdfDocument&, xobjects: const PdfXObjectRef[:] = NO_XOBJECTS[..],
                 fonts: const FontCMap[:] = NO_FONTS[..], cmap_entries: const CMapEntry[:] = NO_CMAP_ENTRIES[..],
                 cmap_utf8: const u8[:] = "") -> bool {
    var inflated: u8[>..] = [];
    for id in ids {
        let dict, end = get_dict(raw, doc.body[..], id);
        if end < 0 { return false; }
        let n, ok = parse_int(field(dict,"/Length"));
        var p = skip_ws(raw,end);
        if !ok || n < 0 || n > FLATE_DEFAULT_MAX_OUT || p+7 > raw.len || raw[p..p+6] != "stream" { return false; }
        p += 6;
        if raw[p] == '\r' { p++; if p < raw.len && raw[p] == '\n' { p++; } }
        else if raw[p] == '\n' { p++; }
        else { return false; }
        if p+n > raw.len { return false; }
        let tail = skip_ws(raw,p+n);
        if tail+9 > raw.len || raw[tail..tail+9] != "endstream" { return false; }
        let bytes = raw[p..p+n];
        let filter = field(dict,"/Filter");
        let page_idx = doc.pages.len;
        let filters = content_filters(filter);
        if filters < 0 { return false; }
        var decoded: u8[>..] = [];
        if (filters & 2) != 0 && !ascii85_decode(bytes,FLATE_DEFAULT_MAX_OUT,decoded) { return false; }
        let payload = if (filters & 2) != 0 { decoded[..] } else { bytes };
        if (filters & 1) != 0 {
            if !inflate_zlib(payload, FLATE_DEFAULT_MAX_OUT, inflated) { return false; }
            doc.flate_streams_decoded++;
            let _, _ = parse_content_stream(inflated[..], page_idx, doc.text_pool, doc.draw_cmds, doc.cmd_text_pool, xobjects, fonts, cmap_entries, cmap_utf8);
        } else {
            let _, _ = parse_content_stream(payload,page_idx,doc.text_pool,doc.draw_cmds,doc.cmd_text_pool, xobjects, fonts, cmap_entries, cmap_utf8);
        }
        if doc.text_pool.len > 67108864 || doc.draw_cmds.len > 1000000 { return false; }
    }
    return true;
}

fn read_annotations(raw: const u8[:], ids: const i64[:], page: PdfPage, doc: PdfDocument&) -> bool {
    for id in ids {
        let ann, end = get_dict(raw,doc.body[..],id);
        if end < 0 { return false; }
        let subtype = field(ann,"/Subtype");
        if subtype == "/Link" {
            var lr: f64[..4] = [];
            if number_array(field(ann, "/Rect"), lr) && lr.len == 4 && doc.links.len < 256 {
                var lnk = PdfLink {
                    page_index: doc.pages.len,
                    x: (lr[0] - page.left) / page.width_pt,
                    y: 1.0 - (lr[3] - page.bottom) / page.height_pt,
                    w: (lr[2] - lr[0]) / page.width_pt,
                    h: (lr[3] - lr[1]) / page.height_pt, ..
                };
                let act = resolve_dict(raw, doc.body[..], field(ann, "/A"));
                var ubuf: u8[>..] = [];
                let uri_raw = field(act, "/URI");
                if uri_raw.len > 0 && annotation_text(uri_raw, ubuf) {
                    lnk.uri.append(ubuf[..min(ubuf.len, 128)]);
                }
                doc.links.push(lnk);
            }
            continue;
        }
        if subtype == "/Widget" {
            var wr: f64[..4] = [];
            if number_array(field(ann, "/Rect"), wr) && wr.len == 4 && doc.widgets.len < 256 {
                let ft = field(ann, "/FT");
                var wd = PdfWidget {
                    page_index: doc.pages.len,
                    x: (wr[0] - page.left) / page.width_pt,
                    y: 1.0 - (wr[3] - page.bottom) / page.height_pt,
                    w: (wr[2] - wr[0]) / page.width_pt,
                    h: (wr[3] - wr[1]) / page.height_pt,
                    is_checkbox: ft == "/Btn", ..
                };
                var nb: u8[>..] = [];
                let t_raw = field(ann, "/T");
                if t_raw.len > 0 && annotation_text(t_raw, nb) { wd.name.append(nb[..min(nb.len, 64)]); }
                let v_raw = field(ann, "/V");
                if wd.is_checkbox {
                    wd.checked = v_raw.len > 0 && v_raw != "/Off";
                } else if v_raw.len > 0 {
                    nb.clear();
                    if annotation_text(v_raw, nb) { wd.value.append(nb[..min(nb.len, 128)]); }
                }
                doc.widgets.push(wd);
            }
            continue;
        }
        let tool = if subtype == "/FreeText" { TOOL_FREETEXT }
            else if subtype == "/Highlight" { TOOL_HIGHLIGHT }
            else if subtype == "/Underline" { TOOL_UNDERLINE }
            else if subtype == "/StrikeOut" { TOOL_STRIKEOUT }
            else if subtype == "/Ink" { TOOL_INK } else { TOOL_SELECT };
        // Unknown annotations stay attached by reference. Preserve their
        // original dictionaries and appearance streams without reinterpretation.
        if tool == TOOL_SELECT { continue; }
        var r: f64[..4] = [];
        if !number_array(field(ann,"/Rect"), r) || r.len != 4 { continue; }
        var text: u8[>..] = [];
        let contents = field(ann,"/Contents");
        if contents.len > 0 && (!annotation_text(contents,text) || text.len > 256) { continue; }
        var a = PdfAnnotation {
            object_id: id, id: doc.next_anno_id, page_index: doc.pages.len, kind: tool,
            x: (r[0]-page.left) / page.width_pt,
            y: 1.0-(r[3]-page.bottom) / page.height_pt,
            w: (r[2]-r[0]) / page.width_pt, h: (r[3]-r[1]) / page.height_pt, ..
        };
        var color: f64[..4] = [];
        if number_array(field(ann,"/C"),color) && color.len == 3 {
            a.color_rgb = pdf_rgb_from_floats(color[0], color[1], color[2]);
        }
        a.text.append(text[..]);
        doc.annotations.push(a);
        doc.next_anno_id++;
    }
    return true;
}

fn read_page(raw: const u8[:], id: i64, tree: const u8[:], doc: PdfDocument&) -> bool {
    let dict, _ = get_dict(raw,doc.body[..],id);
    if field(dict,"/Type") != "/Page" || ref_id(field(dict,"/Parent")) != doc.tree_id { return false; }
    let media = field(dict,"/MediaBox");
    var box: f64[..4] = [];
    if !number_array(if media.len == 0 { field(tree,"/MediaBox") } else { media }, box)
        || box.len != 4 || box[2] - box[0] < 1.0 || box[3] - box[1] < 1.0 { return false; }
    let rotation = field(dict,"/Rotate");
    let rotate = if rotation.len == 0 { field(tree,"/Rotate") } else { rotation };
    var angle = 0;
    if rotate.len > 0 {
        let v, ok = parse_int(rotate);
        if !ok || v % 90 != 0 { return false; }
        angle = (v % 360 + 360) % 360;
    }
    var page = PdfPage { object_id: id, left: box[0], bottom: box[1], orig_index: doc.pages.len,
        width_pt: trunc(box[2]-box[0]+0.5) as i64, height_pt: trunc(box[3]-box[1]+0.5) as i64,
        rotation_deg: angle, text_off: doc.text_pool.len, .. };
    var refs: i64[>..] = [];
    let contents = field(dict,"/Contents");
    let stream_id = ref_id(contents);
    if stream_id > 0 { refs.push(stream_id); }
    else if !ref_list(contents,refs) { return false; }
    var xobjects: PdfXObjectRef[>..] = [];
    read_page_xobjects(raw, dict, doc, xobjects);
    var fonts: FontCMap[>..] = [];
    var cmap_entries: CMapEntry[>..] = [];
    var cmap_utf8: u8[>..] = [];
    read_page_fonts(raw, dict, doc, fonts, cmap_entries, cmap_utf8);
    if !read_contents(raw,refs[..],doc,xobjects[..],fonts[..],cmap_entries[..],cmap_utf8[..]) { return false; }
    page.text_len = doc.text_pool.len - page.text_off;
    let annots, _ = dict_range(dict,"/Annots");
    if annots < 0 || !ref_list(field(dict,"/Annots"),refs) { return false; }
    if !read_annotations(raw,refs[..],page,doc) { return false; }
    doc.pages.push(page);
    return true;
}

fn open_bytes(raw: const u8[:], doc: PdfDocument&) -> bool {
    doc.valid = false;
    doc.pages.clear();
    doc.text_pool.clear();
    doc.form_fields.clear();
    doc.annotations.clear();
    doc.evidence.clear();
    doc.outlines.clear();
    doc.images.clear();
    doc.image_pool.clear();
    doc.links.clear();
    doc.widgets.clear();
    doc.draw_cmds.clear();
    doc.cmd_text_pool.clear();
    doc.flate_streams_decoded = 0;
    doc.undo_ops.clear();
    doc.redo_ops.clear();
    doc.active_page = 0;
    doc.zoom_pct = 100;
    doc.fit_mode = FIT_PAGE;
    doc.dirty = false;
    doc.next_anno_id = 1;
    doc.source.clear();
    doc.offsets.clear();
    doc.body.clear();

    if raw.len < 64 || raw.len > 134217728 || (!starts_with(raw,"%PDF-1.") && !starts_with(raw,"%PDF-2.")) { return false; }
    if raw[7] < '0' || raw[7] > '9' { return false; }
    doc.version_minor = raw[7] - '0';
    doc.source_size = raw.len;
    let last = rfind(raw,"startxref");
    if last < 0 { return false; }
    let pos, end = integer(raw,last+9);
    if pos < 0 || pos + 4 >= last || trim(raw[end..]) != "%%EOF" { return false; }
    if raw[pos..pos+4] == "xref" { return read_classic(raw,doc); }
    var expanded: u8[>..] = [];
    if !expand_xref(raw,pos,expanded) { return false; }
    return read_classic(expanded[..],doc);
}

fn decode_outline_title(raw_title: const u8[:], out: u8[>..]&) {
    out.clear();
    let s = trim(raw_title);
    if s.len >= 2 && s[0] == '(' && s[s.len - 1] == ')' {
        var i = 1;
        while i < s.len - 1 && out.len < 128 {
            if s[i] == '\\' && i + 1 < s.len - 1 {
                i++;
                out.push(s[i]);
            } else {
                out.push(s[i]);
            }
            i++;
        }
    }
}

fn outline_dest_page(dest: const u8[:], doc: const PdfDocument&) -> i64 {
    let s = trim(dest);
    var start = 0;
    if s.len > 0 && s[0] == '[' { start = 1; }
    let pid, _ = reference(s, start);
    if pid <= 0 { return 0; }
    for p, pi in doc.pages {
        if p.object_id == pid { return pi; }
    }
    return 0;
}

fn read_outlines(raw: const u8[:], catalog: const u8[:], doc: PdfDocument&) {
    let oid = ref_id(field(catalog, "/Outlines"));
    if oid <= 0 || oid >= doc.body.len { return; }
    let root, _ = get_dict(raw, doc.body[..], oid);
    var cur = ref_id(field(root, "/First"));
    var visited: bool[>..] = [];
    visited.resize(doc.body.len, false);
    var steps = 0;
    while cur > 0 && cur < doc.body.len && steps < 256 {
        if visited[cur] { break; }
        visited[cur] = true;
        steps++;
        let item, _ = get_dict(raw, doc.body[..], cur);
        var title: u8[>..] = [];
        decode_outline_title(field(item, "/Title"), title);
        if title.len > 0 {
            var entry = PdfOutlineItem { page_index: outline_dest_page(field(item, "/Dest"), doc), depth: 0, .. };
            entry.title.append(title[..min(title.len, 128)]);
            doc.outlines.push(entry);
        }
        cur = ref_id(field(item, "/Next"));
    }
}

fn read_classic(raw: const u8[:], doc: PdfDocument&) -> bool {
    let xref, a, z = read_xref(raw,doc.body,doc.offsets);
    if xref < 0 { return false; }
    doc.xref = xref;
    doc.trailer_off = a;
    doc.trailer_end = z;
    let root = ref_id(field(raw[a..z],"/Root"));
    let catalog, _ = get_dict(raw,doc.body[..],root);
    if field(catalog,"/Type") != "/Catalog" { return false; }
    doc.insert_allowed = insertion_supported(raw,doc.body[..],catalog);
    // Resolve catalog restrictions once, before the organizer paints its buttons.
    doc.order_allowed = true;
    for key in ["/AcroForm","/Outlines","/StructTreeRoot"] {
        let start,_ = dict_range(catalog,key);
        if start != 0 { doc.order_allowed = false; break; }
    }
    doc.tree_id = ref_id(field(catalog,"/Pages"));
    let tree, _ = get_dict(raw,doc.body[..],doc.tree_id);
    if field(tree,"/Type") != "/Pages" { return false; }
    var pages: i64[>..] = [];
    if !ref_list(field(tree,"/Kids"),pages) || pages.len == 0 { return false; }
    let count, ok = parse_int(field(tree,"/Count"));
    if !ok || count != pages.len { return false; }
    var seen: bool[>..] = [];
    seen.resize(doc.body.len, false);
    for id in pages {
        if id >= seen.len || seen[id] { return false; }
        seen[id] = true;
        if !read_page(raw,id,tree,doc) { return false; }
    }
    read_outlines(raw, catalog, doc);
    doc.source.append(raw);
    doc.valid = true;
    return true;
}

// Full-text search across all pages of the PDF document.
fn search_text(doc: const PdfDocument&, query: const u8[:], hits: PdfSearchHit[>..]&) -> i64 {
    return search_window(doc,query,hits,0,9223372036854775807);
}

// Return the full count, but keep only the requested window of hits.
fn search_window(doc: const PdfDocument&, query: const u8[:], hits: PdfSearchHit[>..]&, first: i64, limit: i64, page_index: i64 = -1) -> i64 {
    var count = 0;
    hits.clear();
    if query.len == 0 { return 0; }
    for pi in doc.pages.len {
        if page_index >= 0 && page_index != pi { continue; }
        let pg = doc.pages[pi];
        let txt = doc.text_pool[pg.text_off..pg.text_off + pg.text_len];
        var off = 0;
        while off + query.len <= txt.len {
            let rel = find(txt[off..], query);
            if rel < 0 { break; }
            if count >= first && hits.len < limit {
                hits.push(PdfSearchHit { page_index: pi, offset: off + rel, length: query.len });
            }
            count++;
            off = off + rel + query.len;
        }
    }
    return count;
}

// AcroForm field storage
fn set_form_field(doc: PdfDocument&, name: const u8[:], value: const u8[:]) {
    for i in doc.form_fields.len {
        if doc.form_fields[i].name[..] == name {
            var ff = doc.form_fields[i];
            ff.value.clear();
            ff.value.append(value[..min(value.len, 256)]);
            doc.form_fields[i] = ff;
            doc.dirty = true;
            return;
        }
    }
    var ff = FormField { .. };
    ff.name.append(name[..min(name.len, 64)]);
    ff.value.append(value[..min(value.len, 256)]);
    doc.form_fields.push(ff);
    doc.dirty = true;
}

fn get_form_field(doc: const PdfDocument&, name: const u8[:]) -> const u8[:] {
    for i in doc.form_fields.len {
        if doc.form_fields[i].name[..] == name { return doc.form_fields[i].value[..]; }
    }
    return "";
}

// Annotations with Undo / Redo
fn add_annotation(doc: PdfDocument&, page_idx: i64, kind: i64, x: f64, y: f64, w: f64, h: f64, color_rgb: u32, text: const u8[:]) -> i64 {
    if page_idx < 0 || page_idx >= doc.pages.len { return -1; }
    if text.len > 256 { return -1; }
    let id = doc.next_anno_id;
    doc.next_anno_id++;
    var a = PdfAnnotation {
        id: id, page_index: page_idx, kind: kind,
        x: clamp(x, 0.0, 1.0), y: clamp(y, 0.0, 1.0),
        w: clamp(w, 0.01, 1.0), h: clamp(h, 0.01, 1.0),
        color_rgb: color_rgb, ..
    };
    a.text.append(text);
    let aidx = doc.annotations.len;
    doc.annotations.push(a);
    if doc.undo_ops.len < 64 { doc.undo_ops.push(AnnoOp { is_add: true, anno_index: aidx }); }
    doc.redo_ops.clear();
    doc.dirty = true;
    return id;
}

fn free_text_index(doc: const PdfDocument&, page: i64, id: i64) -> i64 {
    for i in doc.annotations.len {
        let a = doc.annotations[i];
        if a.kind == TOOL_FREETEXT && a.page_index == page && a.id == id && !a.deleted { return i; }
    }
    return -1;
}

// Workspace history replays each replacement against the immutable open-time PDF.
fn set_free_text(doc: PdfDocument&, page: i64, id: i64, text: const u8[:]) -> bool {
    let index = free_text_index(doc,page,id);
    if index < 0 || text.len > 256 { return false; }
    var a = doc.annotations[index];
    if a.object_id != 0 && !a.text_changed {
        let ann, end = get_dict(doc.source[..],doc.body[..],a.object_id);
        // Keep appearance streams, rich text, locks and shared objects intact.
        if end < 0 || field(ann,"/AP").len > 0 || field(ann,"/RC").len > 0 { return false; }
        let flags = field(ann,"/F");
        if flags.len > 0 {
            let f, z = integer(flags,0);
            if z != flags.len || (f & 704) != 0 { return false; }
        }
        for other in doc.annotations {
            if other.id != id && other.object_id == a.object_id { return false; }
        }
    }
    if a.text[..] == text { return true; }
    if doc.undo_ops.len < 64 {
        var op = AnnoOp { anno_index: index, is_text: true, .. };
        op.old_text.append(a.text[..]);
        op.new_text.append(text);
        doc.undo_ops.push(op);
    }
    doc.redo_ops.clear();
    a.text.clear();
    a.text.append(text);
    a.text_changed = true;
    a.placeholder = false;
    doc.annotations[index] = a;
    doc.dirty = true;
    return true;
}

fn delete_annotation(doc: PdfDocument&, anno_id: i64) -> bool {
    for i in doc.annotations.len {
        if doc.annotations[i].id == anno_id && !doc.annotations[i].deleted {
            var a = doc.annotations[i];
            a.deleted = true;
            doc.annotations[i] = a;
            if doc.undo_ops.len < 64 { doc.undo_ops.push(AnnoOp { is_add: false, anno_index: i }); }
            doc.redo_ops.clear();
            doc.dirty = true;
            return true;
        }
    }
    return false;
}

fn undo_annotation(doc: PdfDocument&) -> bool {
    if doc.undo_ops.len == 0 { return false; }
    let op = doc.undo_ops[doc.undo_ops.len - 1];
    doc.undo_ops.pop();
    var a = doc.annotations[op.anno_index];
    if op.is_text {
        a.text.clear();
        a.text.append(op.old_text[..]);
        a.text_changed = true;
    } else {
        a.deleted = op.is_add; // undoing an add deletes; undoing a delete restores
    }
    doc.annotations[op.anno_index] = a;
    if doc.redo_ops.len < 64 { doc.redo_ops.push(op); }
    doc.dirty = true;
    return true;
}

fn redo_annotation(doc: PdfDocument&) -> bool {
    if doc.redo_ops.len == 0 { return false; }
    let op = doc.redo_ops[doc.redo_ops.len - 1];
    doc.redo_ops.pop();
    var a = doc.annotations[op.anno_index];
    if op.is_text {
        a.text.clear();
        a.text.append(op.new_text[..]);
        a.text_changed = true;
    } else {
        a.deleted = !op.is_add;
    }
    doc.annotations[op.anno_index] = a;
    if doc.undo_ops.len < 64 { doc.undo_ops.push(op); }
    doc.dirty = true;
    return true;
}

fn active_annotation_count(doc: const PdfDocument&) -> i64 {
    var c = 0;
    for a in doc.annotations { if !a.deleted { c++; } }
    return c;
}

// Page Organizer: Rotate (+90/+180/+270), Swap/Reorder, Delete (guarded by policy::pdf_delete_page_allowed)
fn rotate_page(doc: PdfDocument&, page_idx: i64, delta_deg: i64) -> bool {
    if page_idx < 0 || page_idx >= doc.pages.len { return false; }
    var next_rot = (doc.pages[page_idx].rotation_deg + delta_deg) % 360;
    if next_rot < 0 { next_rot += 360; }
    if !policy::pdf_rotation_ok(next_rot) { return false; }
    var pg = doc.pages[page_idx];
    pg.rotation_deg = next_rot;
    doc.pages[page_idx] = pg;
    doc.dirty = true;
    return true;
}

// An insertion keeps existing page IDs intact. Declared signatures, dynamic
// forms and page labels require more than a change to the page tree.
fn insertion_supported(raw: const u8[:], body: const i64[:], catalog: const u8[:]) -> bool {
    let perms, _ = dict_range(catalog,"/Perms");
    let labels, _ = dict_range(catalog,"/PageLabels");
    let a,z = dict_range(catalog,"/AcroForm");
    if perms != 0 || labels != 0 || a < 0 { return false; }
    if a == 0 { return true; }
    let entry = catalog[a..z];
    let indirect, _ = get_dict(raw,body,ref_id(entry));
    let form = if starts_with(entry,"<<") { entry } else { indirect };
    let xfa, _ = dict_range(form,"/XFA");
    let flags, end = dict_range(form,"/SigFlags");
    if xfa != 0 || flags < 0 || (flags > 0 && form[flags..end] != "0") { return false; }
    var ids: i64[>..] = [];
    let fields = field(form,"/Fields");
    if fields.len == 0 || !ref_list(fields,ids) { return false; }
    for id in ids {
        let item, _ = get_dict(raw,body,id);
        let kind = field(item,"/FT");
        if kind != "/Tx" && kind != "/Btn" && kind != "/Ch" { return false; }
    }
    return true;
}

fn can_insert_blank_page(doc: const PdfDocument&) -> bool {
    return doc.valid && doc.insert_allowed && doc.form_fields.len == 0 && doc.pages.len < 4096;
}

fn insert_blank_page(doc: PdfDocument&, index: i64) -> bool {
    if !can_insert_blank_page(doc) || index < 0 || index > doc.pages.len { return false; }
    var next = doc.offsets.len;
    for p in doc.pages { if p.object_id == 0 { next++; } }
    for a in doc.annotations { if a.object_id == 0 && !a.deleted { next++; } }
    if next >= PDF_MAX_OBJECTS { return false; }
    let blank = PdfPage { orig_index: -1, .. };
    var i = doc.pages.len;
    doc.pages.push(blank);
    while i > index {
        doc.pages[i] = doc.pages[i-1];
        i--;
    }
    doc.pages[index] = blank;
    for &a in doc.annotations { if a.page_index >= index { a.page_index++; } }
    for &cmd in doc.draw_cmds { if cmd.page_index >= index { cmd.page_index++; } }
    for &ev in doc.evidence { if ev.page_index >= index { ev.page_index++; } }
    doc.active_page = index;
    doc.dirty = true;
    return true;
}

// Zoom helper guarded by policy::pdf_zoom_ok
fn set_zoom(doc: PdfDocument&, zoom_pct: i64) -> bool {
    if !policy::pdf_zoom_ok(zoom_pct) { return false; }
    doc.zoom_pct = zoom_pct;
    return true;
}

// PdfEvidenceOverlay region management
fn add_evidence_region(doc: PdfDocument&, id: const u8[:], page_idx: i64, x: f64, y: f64, w: f64, h: f64, label: const u8[:]) -> bool {
    if page_idx < 0 || page_idx >= doc.pages.len { return false; }
    var ev = EvidenceRegion {
        page_index: page_idx,
        x_norm: clamp(x, 0.0, 1.0), y_norm: clamp(y, 0.0, 1.0),
        w_norm: clamp(w, 0.01, 1.0), h_norm: clamp(h, 0.01, 1.0),
        active: false, ..
    };
    ev.id.append(id[..min(id.len, 64)]);
    ev.label.append(label[..min(label.len, 128)]);
    doc.evidence.push(ev);
    return true;
}

fn activate_evidence(doc: PdfDocument&, id: const u8[:]) -> bool {
    var found = false;
    for i in doc.evidence.len {
        var ev = doc.evidence[i];
        ev.active = ev.id[..] == id;
        if ev.active {
            doc.active_page = ev.page_index;
            found = true;
        }
        doc.evidence[i] = ev;
    }
    return found;
}

// Append revisions to source objects. Keep every original byte, including
// binary images, fonts, annotations, XObjects and unknown catalog metadata.
fn write_annotation(a: PdfAnnotation, page: PdfPage, id: i64, out: u8[>..]&) -> bool {
    let subtype = if a.kind == TOOL_FREETEXT { "/FreeText" }
        else if a.kind == TOOL_HIGHLIGHT { "/Highlight" }
        else if a.kind == TOOL_UNDERLINE { "/Underline" }
        else if a.kind == TOOL_STRIKEOUT { "/StrikeOut" } else { "" };
    // The model has no InkList coordinates. Never manufacture a stroke.
    if subtype.len == 0 { return false; }
    let x0 = trunc(page.left + a.x * page.width_pt) as i64;
    let y1 = trunc(page.bottom + (1.0-a.y) * page.height_pt) as i64;
    let x1 = x0 + max(1, trunc(a.w * page.width_pt) as i64);
    let y0 = y1 - max(1, trunc(a.h * page.height_pt) as i64);
    format(out,id," 0 obj\n<< /Type /Annot /Subtype ",subtype," /P ",page.object_id," 0 R /Rect [",x0," ",y0," ",x1," ",y1,"]");
    out.append(" /Contents ");
    annotation_contents(out,a.text[..]);
    if a.kind == TOOL_FREETEXT {
        out.append(" /DA (/Helv 12 Tf 0 g)");
    } else {
        format(out," /QuadPoints [",x0," ",y1," ",x1," ",y1," ",x0," ",y0," ",x1," ",y0,"]");
    }
    out.append(" /C [");
    let rgb: i64 = a.color_rgb;
    for i in 3 {
        let v = (rgb >> (16-i*8)) & 255;
        // PDF numbers do not support scientific notation.
        if v == 0 { out.append("0 "); }
        else if v == 255 { out.append("1 "); }
        else {
            let digits = (v * 10000 + 127) / 255;
            out.append("0.");
            if digits < 1000 { out.push('0'); }
            if digits < 100 { out.push('0'); }
            format(out,digits," ");
        }
    }
    out.append("] /F 4 >>\nendobj\n");
    return true;
}

fn write_revision(doc: const PdfDocument&, out: u8[>..]&, snapshot: bool = false) -> bool {
    if !doc.valid || doc.source.len == 0 || doc.pages.len == 0 || doc.form_fields.len > 0 { return false; }
    if !doc.dirty && !snapshot { out.append(doc.source[..doc.source_size]); return true; }
    // A normalized classic table exists only in memory for stream inputs.
    let stream = doc.source.len > doc.source_size;
    out.append(doc.source[..doc.source_size]);
    var offsets: i64[>..] = [];
    offsets.append(doc.offsets[..]);
    if stream {
        for &offset in offsets { if offset >= doc.source_size { offset = 0; } }
    }
    var kids: u8[>..] = [];
    var refs: i64[>..] = [];
    var annots: u8[>..] = [];
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    // Display sizes are rounded to points. Keep the A4 media and crop boxes
    // exact and override any crop inherited from the existing page tree.
    let blank = str("<< /Type /Page /Parent ",doc.tree_id," 0 R /Resources << >>",
        " /MediaBox [0 0 595.28 841.89] /CropBox [0 0 595.28 841.89] >>");
    out.push('\n');
    kids.push('[');
    for pi in doc.pages.len {
        var page = doc.pages[pi];
        let original, end = get_dict(doc.source[..],doc.body[..],page.object_id);
        let inserted = page.object_id == 0 && page.orig_index == -1;
        if inserted {
            if offsets.len >= PDF_MAX_OBJECTS { return false; }
            // Reserve the ID before writing any new annotations with a /P link.
            page.object_id = offsets.len;
            offsets.push(0);
        } else if end < 0 { return false; }
        let id = page.object_id;
        let dict = if inserted { blank[..] } else { original };
        if !policy::pdf_rotation_ok(page.rotation_deg) { return false; }
        format(kids,id," 0 R ");
        if !replace_value(dict,"/Rotate", str(page.rotation_deg),first) { return false; }
        if !ref_list(field(dict,"/Annots"),refs) { return false; }
        annots.clear();
        annots.push('[');
        for ref in refs {
            var removed = false;
            for a in doc.annotations {
                if a.object_id == ref && a.page_index == pi && a.deleted { removed = true; }
            }
            if !removed { format(annots,ref," 0 R "); }
        }
        for a in doc.annotations {
            if a.page_index != pi || a.deleted { continue; }
            if a.object_id > 0 && a.text_changed {
                let ann, end = get_dict(doc.source[..],doc.body[..],a.object_id);
                var contents: u8[>..] = [];
                var updated: u8[>..] = [];
                annotation_contents(contents,a.text[..]);
                if end < 0 || !replace_value(ann,"/Contents",contents[..],updated) { return false; }
                offsets[a.object_id] = out.len;
                format(out,a.object_id," 0 obj\n",updated[..],"\nendobj\n");
            } else if a.object_id == 0 {
                let next = offsets.len;
                if next >= PDF_MAX_OBJECTS { return false; }
                offsets.push(out.len);
                if !write_annotation(a,page,next,out) { return false; }
                format(annots,next," 0 R ");
            }
        }
        annots.push(']');
        if !replace_value(first[..],"/Annots",annots[..],second) { return false; }
        offsets[id] = out.len;
        format(out,id," 0 obj\n",second[..],"\nendobj\n");
    }
    kids.push(']');
    let tree, _ = get_dict(doc.source[..], doc.body[..],doc.tree_id);
    if !replace_value(tree,"/Kids",kids[..],first) || !replace_value(first[..],"/Count",str(doc.pages.len),second) { return false; }
    offsets[doc.tree_id] = out.len;
    format(out,doc.tree_id," 0 obj\n",second[..],"\nendobj\n");

    let trailer = doc.source[doc.trailer_off..doc.trailer_end];
    if stream {
        // Materialize only compressed objects not superseded by this edit.
        for id in doc.offsets.len {
            if id == 0 || offsets[id] != 0 { continue; }
            let start = doc.body[id];
            let end = value_end(doc.source[..],start,0);
            if end <= start { return false; }
            offsets[id] = out.len;
            format(out,id," 0 obj\n",doc.source[start..end],"\nendobj\n");
        }
        return write_stream_index(out,offsets[..],trailer);
    }
    if !replace_value(trailer,"/Size",str(offsets.len),first) ||
       !replace_value(first[..],"/Prev",str(doc.xref),second) { return false; }
    return write_index(out,offsets[..],second[..]);
}

fn export_organized_pdf(doc: const PdfDocument&, out: u8[>..]&) -> bool {
    out.clear();
    if !write_revision(doc,out) { out.clear(); return false; }
    return true;
}
