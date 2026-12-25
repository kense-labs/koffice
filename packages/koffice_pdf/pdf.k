// Pure K PDF Inspector, Search Engine, AcroForm Store, 5-Tool Annotation Engine
// with Undo/Redo, Page Organizer (Rotate/Reorder/Delete/Export), and Evidence Overlay.
// Package `koffice_pdf` is also the sole FFI-allowlisted boundary for optional locked PDFium rasterization.
namespace pdf;
import std;
import koffice_policy;
import .flate;
import .vector_render;

const TOOL_SELECT: i64 = 0;
const TOOL_HIGHLIGHT: i64 = 1;
const TOOL_UNDERLINE: i64 = 2;
const TOOL_STRIKEOUT: i64 = 3;
const TOOL_INK: i64 = 4;
const TOOL_FREETEXT: i64 = 5;

const FIT_ACTUAL: i64 = 0; // 100%
const FIT_PAGE: i64 = 1;
const FIT_WIDTH: i64 = 2;

struct PdfPage {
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
}

root struct PdfDocument {
    valid: bool = false,
    version_minor: i64 = 4,
    active_page: i64 = 0,
    zoom_pct: i64 = 100,
    fit_mode: i64 = FIT_WIDTH,
    active_tool: i64 = TOOL_SELECT,
    nav_open: bool = true,
    next_anno_id: i64 = 1,
    dirty: bool = false,
    pages: PdfPage[>..] = [],
    text_pool: u8[>..] = [],
    form_fields: FormField[>..] = [],
    annotations: PdfAnnotation[>..] = [],
    evidence: EvidenceRegion[>..] = [],
    draw_cmds: PdfDrawCmd[>..] = [],
    cmd_text_pool: u8[>..] = [],
    flate_streams_decoded: i64 = 0,
    undo_ops: AnnoOp[..64] = [],
    redo_ops: AnnoOp[..64] = [],
}

// Validate & parse PDF bytes: checks %PDF-1./2. header, %%EOF trailer, xref/startxref,
// /Type /Page objects, MediaBox dimensions, and extracts searchable BT..Tj..ET text runs.
fn open_bytes(raw: const u8[:], doc: PdfDocument&) -> bool {
    doc.valid = false;
    doc.pages.clear();
    doc.text_pool.clear();
    doc.form_fields.clear();
    doc.annotations.clear();
    doc.evidence.clear();
    doc.draw_cmds.clear();
    doc.cmd_text_pool.clear();
    doc.flate_streams_decoded = 0;
    doc.undo_ops.clear();
    doc.redo_ops.clear();
    doc.active_page = 0;
    doc.zoom_pct = 100;
    doc.dirty = false;

    if raw.len < 64 { return false; }
    if !starts_with(raw, "%PDF-1.") && !starts_with(raw, "%PDF-2.") { return false; }
    if find(raw, "%%EOF") < 0 { return false; }
    if find(raw, "startxref") < 0 && find(raw, "/Root") < 0 { return false; }
    if find(raw, "/Type") < 0 { return false; }

    if raw.len > 7 && raw[7] >= '0' && raw[7] <= '9' {
        doc.version_minor = raw[7] - '0';
    }

    // Decode all streams (plain or RFC 1950/1951 /FlateDecode) and extract text + vector draw commands
    var all_text_offs: i64[>..] = [];
    var all_text_lens: i64[>..] = [];
    var sp = 0;
    var stream_idx = 0;
    var inflated: u8[>..] = [];
    while sp < raw.len {
        let st = find(raw[sp..], "stream");
        if st < 0 { break; }
        let hdr_start = max(sp, sp + st - 256);
        let dict_hdr = raw[hdr_start..sp + st];
        let is_flate = find(dict_hdr, "/FlateDecode") >= 0;
        var s0 = sp + st + 6;
        // Skip single EOL after 'stream' keyword per PDF spec (CRLF or LF)
        if s0 < raw.len && raw[s0] == '\r' { s0++; }
        if s0 < raw.len && raw[s0] == '\n' { s0++; }
        let en = find(raw[s0..], "endstream");
        if en < 0 { break; }
        var s_end = s0 + en;
        if s_end > s0 && raw[s_end - 1] == '\n' { s_end--; }
        if s_end > s0 && raw[s_end - 1] == '\r' { s_end--; }
        let chunk = raw[s0..s_end];

        var toff = doc.text_pool.len;
        var tlen = 0;
        if is_flate && inflate_zlib(chunk, FLATE_DEFAULT_MAX_OUT, inflated) {
            doc.flate_streams_decoded++;
            let a, b = parse_content_stream(inflated[..], stream_idx, doc.text_pool, doc.draw_cmds, doc.cmd_text_pool);
            toff = a; tlen = b;
        } else {
            let a, b = parse_content_stream(chunk, stream_idx, doc.text_pool, doc.draw_cmds, doc.cmd_text_pool);
            toff = a; tlen = b;
        }
        all_text_offs.push(toff);
        all_text_lens.push(tlen);
        stream_idx++;
        sp = s0 + en + 9;
    }

    // Scan /Type /Page objects (excluding /Type /Pages)
    var pos = 0;
    var p_idx = 0;
    while pos < raw.len {
        let rel = find(raw[pos..], "/Type");
        if rel < 0 { break; }
        var q = pos + rel + 5;
        while q < raw.len && (raw[q] == ' ' || raw[q] == '\n' || raw[q] == '\r' || raw[q] == '\t') { q++; }
        if q + 5 <= raw.len && raw[q..q + 5] == "/Page" {
            let next_ch = if q + 5 < raw.len { raw[q + 5] } else { ' ' };
            if next_ch != 's' && !(next_ch >= 'a' && next_ch <= 'z') && !(next_ch >= 'A' && next_ch <= 'Z') {
                var w_pt = 595;
                var h_pt = 842;
                let obj_end_rel = find(raw[q..], "endobj");
                let seg_end = if obj_end_rel > 0 { q + obj_end_rel } else { min(raw.len, q + 256) };
                let seg = raw[q..seg_end];
                let mb = find(seg, "/MediaBox");
                if mb >= 0 {
                    let lb = find(seg[mb..], "[");
                    let rb = find(seg[mb..], "]");
                    if lb >= 0 && rb > lb {
                        let box = trim(seg[mb + lb + 1..mb + rb]);
                        // Parse 4 numbers: x0 y0 x1 y1
                        var nums: i64[..4] = [];
                        var bi = 0;
                        while bi < box.len && nums.len < 4 {
                            while bi < box.len && (box[bi] == ' ' || box[bi] == '\t') { bi++; }
                            let ns = bi;
                            while bi < box.len && ((box[bi] >= '0' && box[bi] <= '9') || box[bi] == '-' || box[bi] == '.') { bi++; }
                            if bi > ns {
                                let dot = find(box[ns..bi], ".");
                                let int_s = if dot >= 0 { box[ns..ns + dot] } else { box[ns..bi] };
                                let v, okv = parse_int(int_s);
                                if okv { nums.push(v); }
                            }
                        }
                        if nums.len == 4 && nums[2] > nums[0] && nums[3] > nums[1] {
                            w_pt = nums[2] - nums[0];
                            h_pt = nums[3] - nums[1];
                        }
                    }
                }
                let toff = if p_idx < all_text_offs.len { all_text_offs[p_idx] } else { 0 };
                let tlen = if p_idx < all_text_lens.len { all_text_lens[p_idx] } else { 0 };
                doc.pages.push(PdfPage {
                    orig_index: p_idx, width_pt: w_pt, height_pt: h_pt,
                    rotation_deg: 0, text_off: toff, text_len: tlen,
                });
                p_idx++;
            }
        }
        pos = q + 1;
    }

    if doc.pages.len == 0 { return false; }
    doc.valid = true;
    return true;
}

// Full-text search across all pages of the PDF document.
fn search_text(doc: const PdfDocument&, query: const u8[:], hits: PdfSearchHit[>..]&) -> i64 {
    hits.clear();
    if query.len == 0 { return 0; }
    for pi in doc.pages.len {
        let pg = doc.pages[pi];
        let txt = doc.text_pool[pg.text_off..pg.text_off + pg.text_len];
        var off = 0;
        while off + query.len <= txt.len {
            let rel = find(txt[off..], query);
            if rel < 0 { break; }
            hits.push(PdfSearchHit { page_index: pi, offset: off + rel, length: query.len });
            off = off + rel + query.len;
        }
    }
    return hits.len;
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
    let id = doc.next_anno_id;
    doc.next_anno_id++;
    var a = PdfAnnotation {
        id: id, page_index: page_idx, kind: kind,
        x: clamp(x, 0.0, 1.0), y: clamp(y, 0.0, 1.0),
        w: clamp(w, 0.01, 1.0), h: clamp(h, 0.01, 1.0),
        color_rgb: color_rgb, ..
    };
    a.text.append(text[..min(text.len, 256)]);
    let aidx = doc.annotations.len;
    doc.annotations.push(a);
    if doc.undo_ops.len < 64 { doc.undo_ops.push(AnnoOp { is_add: true, anno_index: aidx }); }
    doc.redo_ops.clear();
    doc.dirty = true;
    return id;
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
    a.deleted = op.is_add; // undoing an add deletes; undoing a delete restores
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
    a.deleted = !op.is_add;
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

fn swap_pages(doc: PdfDocument&, a: i64, b: i64) -> bool {
    if a < 0 || b < 0 || a >= doc.pages.len || b >= doc.pages.len || a == b { return false; }
    let tmp = doc.pages[a];
    doc.pages[a] = doc.pages[b];
    doc.pages[b] = tmp;
    doc.dirty = true;
    return true;
}

fn delete_page(doc: PdfDocument&, page_idx: i64) -> bool {
    if !policy::pdf_delete_page_allowed(doc.pages.len) { return false; }
    if page_idx < 0 || page_idx >= doc.pages.len { return false; }
    var keep: PdfPage[>..] = [];
    for i in doc.pages.len {
        if i != page_idx { keep.push(doc.pages[i]); }
    }
    doc.pages.clear();
    for p in keep { doc.pages.push(p); }
    if doc.active_page >= doc.pages.len { doc.active_page = doc.pages.len - 1; }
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

// Export organized/rotated/annotated PDF back to a standards-compliant PDF 1.4 byte stream.
fn export_organized_pdf(doc: const PdfDocument&, out: u8[>..]&) -> bool {
    out.clear();
    if doc.pages.len == 0 { return false; }
    var offsets: i64[>..] = [];
    out.append("%PDF-1.4\n");

    offsets.push(out.len);
    out.append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");

    offsets.push(out.len);
    out.append("2 0 obj\n<< /Type /Pages /Kids [");
    for p in doc.pages.len {
        if p > 0 { out.push(' '); }
        format(out, 4 + p * 2);
        out.append(" 0 R");
    }
    out.append("] /Count ");
    format(out, doc.pages.len);
    out.append(" >>\nendobj\n");

    offsets.push(out.len);
    out.append("3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n");

    for p in doc.pages.len {
        let pg = doc.pages[p];
        let page_obj = 4 + p * 2;
        let content_obj = page_obj + 1;
        offsets.push(out.len);
        format(out, page_obj);
        out.append(" 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ");
        format(out, pg.width_pt); out.push(' '); format(out, pg.height_pt);
        out.append("] /Rotate ");
        format(out, pg.rotation_deg);
        out.append(" /Resources << /Font << /F1 3 0 R >> >> /Contents ");
        format(out, content_obj);
        out.append(" 0 R >>\nendobj\n");

        var stream: u8[>..] = [];
        let txt = doc.text_pool[pg.text_off..pg.text_off + pg.text_len];
        stream.append("BT /F1 12 Tf 72 720 Td (");
        for ch in txt {
            if ch == '(' || ch == ')' || ch == '\\' { stream.push('\\'); stream.push(ch); }
            else if ch >= 32 && ch <= 126 { stream.push(ch); }
            else { stream.push(' '); }
        }
        stream.append(") Tj ET\n");

        offsets.push(out.len);
        format(out, content_obj);
        out.append(" 0 obj\n<< /Length ");
        format(out, stream.len);
        out.append(" >>\nstream\n");
        out.append(stream[..]);
        out.append("endstream\nendobj\n");
    }

    let xref_off = out.len;
    let total_objs = offsets.len + 1;
    out.append("xref\n0 ");
    format(out, total_objs);
    out.append("\n0000000000 65535 f \n");
    for off in offsets {
        var digits: u8[>..] = [];
        format(digits, off);
        var zeros = 10 - digits.len;
        while zeros > 0 { out.push('0'); zeros--; }
        out.append(digits[..]);
        out.append(" 00000 n \n");
    }
    out.append("trailer\n<< /Size ");
    format(out, total_objs);
    out.append(" /Root 1 0 R >>\nstartxref\n");
    format(out, xref_off);
    out.append("\n%%EOF\n");
    return true;
}
