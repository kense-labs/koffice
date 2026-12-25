// Pure K Document (Writer) Domain Model:
// Section page layout (A3/A4/A5/Letter/Legal/Tabloid/Custom, columns 1..6,
// margins, headers/footers, line/page numbers), References (TOC, footnotes,
// endnotes, captions, APA/MLA/Chicago/IEEE bibliography, index), Fields
// (refresh/lock/unlock/unlink), Mail Merge filtering, Track Changes with
// immutable audit trail, Comments/Replies, and Searchable PDF 1.4 export.
namespace writer;
import std;
import koffice_policy;
import koffice_layout;

// Page size presets (96 DPI CSS px matching aster-office & OOXML)
const PAGE_A3: i64 = 0;      // 1123 x 1587
const PAGE_A4: i64 = 1;      // 794 x 1123
const PAGE_A5: i64 = 2;      // 559 x 794
const PAGE_LETTER: i64 = 3;  // 816 x 1056
const PAGE_LEGAL: i64 = 4;   // 816 x 1344
const PAGE_TABLOID: i64 = 5; // 1056 x 1632
const PAGE_CUSTOM: i64 = 6;

const ORIENT_PORTRAIT: i64 = 0;
const ORIENT_LANDSCAPE: i64 = 1;

const LINE_NUM_NONE: i64 = 0;
const LINE_NUM_CONTINUOUS: i64 = 1;
const LINE_NUM_RESTART_PAGE: i64 = 2;
const LINE_NUM_RESTART_SECTION: i64 = 3;

const BIB_APA: i64 = 0;
const BIB_MLA: i64 = 1;
const BIB_CHICAGO: i64 = 2;
const BIB_IEEE: i64 = 3;

const REV_INSERT: i64 = 0;
const REV_DELETE: i64 = 1;
const REV_FORMAT: i64 = 2;

const REV_PENDING: i64 = 0;
const REV_ACCEPTED: i64 = 1;
const REV_REJECTED: i64 = 2;

const BLK_PARA: i64 = 0;
const BLK_HEADING: i64 = 1;
const BLK_TABLE: i64 = 2;
const BLK_PAGE_BREAK: i64 = 3;

struct SectionSpec {
    size_preset: i64 = PAGE_A4,
    orientation: i64 = ORIENT_PORTRAIT,
    width_px: i64 = 794,
    height_px: i64 = 1123,
    margin_top: i64 = 96,
    margin_bottom: i64 = 96,
    margin_left: i64 = 96,
    margin_right: i64 = 96,
    gutter: i64 = 0,
    columns: i64 = 1,
    col_spacing_px: i64 = 36,
    col_separator: bool = false,
    line_num_mode: i64 = LINE_NUM_NONE,
    page_num_start: i64 = 1,
    different_first_page: bool = false,
    different_odd_even: bool = false,
    page_border: bool = false,
    page_color_rgb: u32 = 0xFFFFFF,
    header_default: u8[..128] = "",
    footer_default: u8[..128] = "",
    header_first: u8[..128] = "",
    footer_first: u8[..128] = "",
}

fn section_from_preset(preset: i64, orientation: i64) -> SectionSpec {
    var s = SectionSpec { size_preset: preset, orientation: orientation, .. };
    if preset == PAGE_A3 { s.width_px = 1123; s.height_px = 1587; }
    else if preset == PAGE_A4 { s.width_px = 794; s.height_px = 1123; }
    else if preset == PAGE_A5 { s.width_px = 559; s.height_px = 794; }
    else if preset == PAGE_LETTER { s.width_px = 816; s.height_px = 1056; }
    else if preset == PAGE_LEGAL { s.width_px = 816; s.height_px = 1344; }
    else if preset == PAGE_TABLOID { s.width_px = 1056; s.height_px = 1632; }
    if orientation == ORIENT_LANDSCAPE {
        let tmp = s.width_px;
        s.width_px = s.height_px;
        s.height_px = tmp;
    }
    return s;
}

fn section_set_columns(s: SectionSpec&, cols: i64) -> bool {
    if !policy::docx_columns_ok(cols) { return false; }
    s.columns = cols;
    return true;
}

fn section_set_margins(s: SectionSpec&, top: i64, bottom: i64, left: i64, right: i64) -> bool {
    if !policy::docx_margins_ok(s.width_px, s.height_px, left, right, top, bottom) { return false; }
    s.margin_top = top;
    s.margin_bottom = bottom;
    s.margin_left = left;
    s.margin_right = right;
    return true;
}

struct DocBlock {
    kind: i64 = BLK_PARA,
    heading_level: i64 = 0, // 1..6 for BLK_HEADING
    height_px: i64 = 24,
    keep_with_next: bool = false,
    keep_together: bool = false,
    repeat_header_height: i64 = 0,
    text_off: i64 = 0,
    text_len: i64 = 0,
}

struct FieldItem {
    id: i64 = 0,
    code: u8[..64] = "",      // PAGE, NUMPAGES, DATE, AUTHOR, TITLE, REF
    result: u8[..128] = "",
    locked: bool = false,
    unlinked: bool = false,
}

struct BibEntry {
    cite_key: u8[..32] = "",
    author: u8[..64] = "",
    title: u8[..96] = "",
    year: u8[..16] = "",
    venue: u8[..64] = "",
}

struct NoteItem {
    id: i64 = 0,
    is_endnote: bool = false,
    anchor_block: i64 = 0,
    text: u8[..256] = "",
}

struct RevisionItem {
    id: i64 = 0,
    kind: i64 = REV_INSERT,
    status: i64 = REV_PENDING,
    author: u8[..64] = "",
    timestamp: u8[..32] = "",
    text: u8[..256] = "",
}

struct AuditRecord {
    rev_id: i64 = 0,
    decision: i64 = REV_ACCEPTED,
    reviewer: u8[..64] = "",
}

struct CommentReply {
    comment_id: i64 = 0,
    author: u8[..64] = "",
    text: u8[..256] = "",
}

struct CommentItem {
    id: i64 = 0,
    author: u8[..64] = "",
    anchor_path: u8[..64] = "",
    text: u8[..256] = "",
    resolved: bool = false,
    deleted: bool = false,
}

struct TocEntry {
    level: i64 = 1,
    page_num: i64 = 1,
    title: u8[..128] = "",
}

root struct WriterDocument {
    title: u8[..128] = "",
    author: u8[..64] = "",
    date_str: u8[..32] = "2026-12-25",
    track_changes: bool = false,
    section: SectionSpec = SectionSpec { .. },
    blocks: DocBlock[>..] = [],
    text_pool: u8[>..] = [],
    fields: FieldItem[>..] = [],
    notes: NoteItem[>..] = [],
    bib: BibEntry[>..] = [],
    revisions: RevisionItem[>..] = [],
    audit_trail: AuditRecord[>..] = [],
    comments: CommentItem[>..] = [],
    replies: CommentReply[>..] = [],
}

fn doc_init(d: WriterDocument&, title: const u8[:], author: const u8[:]) {
    d.title.clear(); d.title.append(title[..min(title.len, 128)]);
    d.author.clear(); d.author.append(author[..min(author.len, 64)]);
    d.section = section_from_preset(PAGE_A4, ORIENT_PORTRAIT);
    d.track_changes = false;
    d.blocks.clear();
    d.text_pool.clear();
    d.fields.clear();
    d.notes.clear();
    d.bib.clear();
    d.revisions.clear();
    d.audit_trail.clear();
    d.comments.clear();
    d.replies.clear();
}

fn add_paragraph(d: WriterDocument&, text: const u8[:], height_px: i64) -> i64 {
    let off = d.text_pool.len;
    d.text_pool.append(text);
    d.blocks.push(DocBlock {
        kind: BLK_PARA, height_px: max(18, height_px),
        text_off: off, text_len: text.len, ..
    });
    return d.blocks.len - 1;
}

fn add_heading(d: WriterDocument&, level: i64, text: const u8[:]) -> i64 {
    let off = d.text_pool.len;
    d.text_pool.append(text);
    let lv = clamp(level, 1, 6);
    let h = if lv == 1 { 40 } else if lv == 2 { 32 } else { 26 };
    d.blocks.push(DocBlock {
        kind: BLK_HEADING, heading_level: lv, height_px: h,
        keep_with_next: true, keep_together: true,
        text_off: off, text_len: text.len, ..
    });
    return d.blocks.len - 1;
}

fn add_table_block(d: WriterDocument&, label: const u8[:], height_px: i64, repeat_header_px: i64) -> i64 {
    let off = d.text_pool.len;
    d.text_pool.append(label);
    d.blocks.push(DocBlock {
        kind: BLK_TABLE, height_px: max(36, height_px),
        repeat_header_height: max(0, repeat_header_px),
        text_off: off, text_len: label.len, ..
    });
    return d.blocks.len - 1;
}

fn add_page_break(d: WriterDocument&) -> i64 {
    d.blocks.push(DocBlock { kind: BLK_PAGE_BREAK, height_px: 0, .. });
    return d.blocks.len - 1;
}

// Paginate WriterDocument using koffice_layout Protocol v16.
fn paginate_doc(d: const WriterDocument&, res: layout::LayoutResult&) -> bool {
    var blks: layout::Block[>..] = [];
    var page_break_pending = false;
    for i in d.blocks.len {
        let b = d.blocks[i];
        if b.kind == BLK_PAGE_BREAK {
            page_break_pending = true;
            continue;
        }
        let blk = layout::Block {
            id: i,
            height: b.height_px,
            break_before: page_break_pending,
            keep_together: b.keep_together,
            keep_with_next: b.keep_with_next,
            repeat_header_height: b.repeat_header_height,
            ..
        };
        blks.push(blk);
        page_break_pending = false;
    }
    let pm = layout::PageMetrics {
        width: d.section.width_px,
        height: d.section.height_px,
        margin_top: d.section.margin_top,
        margin_right: d.section.margin_right,
        margin_bottom: d.section.margin_bottom,
        margin_left: d.section.margin_left,
        ..
    };
    return layout::paginate(pm, blks[..], 0, 1, res);
}

// Build Table of Contents with page numbers derived from actual layout pagination.
fn build_toc(d: const WriterDocument&, out: TocEntry[>..]&) {
    out.clear();
    var lr = layout::LayoutResult { .. };
    paginate_doc(d, lr);
    for pi in lr.placements.len {
        let pl = lr.placements[pi];
        if pl.block_id >= 0 && pl.block_id < d.blocks.len {
            let b = d.blocks[pl.block_id];
            if b.kind == BLK_HEADING {
                var te = TocEntry {
                    level: b.heading_level,
                    page_num: d.section.page_num_start + pl.page_index,
                    ..
                };
                let txt = d.text_pool[b.text_off..b.text_off + b.text_len];
                te.title.append(txt[..min(txt.len, 128)]);
                out.push(te);
            }
        }
    }
}

// Format a bibliography entry in APA, MLA, Chicago, or IEEE citation style.
fn format_citation(e: BibEntry, style: i64, index_1based: i64, out: u8[>..]&) {
    out.clear();
    if style == BIB_APA {
        out.append(e.author[..]); out.append(" ("); out.append(e.year[..]); out.append("). ");
        out.append(e.title[..]); out.append(". "); out.append(e.venue[..]); out.push('.');
    } else if style == BIB_MLA {
        out.append(e.author[..]); out.append(". \""); out.append(e.title[..]); out.append(".\" ");
        out.append(e.venue[..]); out.append(", "); out.append(e.year[..]); out.push('.');
    } else if style == BIB_CHICAGO {
        out.append(e.author[..]); out.append(". "); out.append(e.year[..]); out.append(". \"");
        out.append(e.title[..]); out.append(".\" "); out.append(e.venue[..]); out.push('.');
    } else {
        out.push('['); format(out, index_1based); out.append("] ");
        out.append(e.author[..]); out.append(", \""); out.append(e.title[..]); out.append(",\" ");
        out.append(e.venue[..]); out.append(", "); out.append(e.year[..]); out.push('.');
    }
}

// Fields management: add / refresh / lock / unlock / unlink
fn add_field(d: WriterDocument&, code: const u8[:]) -> i64 {
    let id = d.fields.len + 1;
    var f = FieldItem { id: id, .. };
    f.code.append(code[..min(code.len, 64)]);
    d.fields.push(f);
    return id;
}

fn refresh_fields(d: WriterDocument&, total_pages: i64) -> i64 {
    var updated = 0;
    for i in d.fields.len {
        var f = d.fields[i];
        if f.locked || f.unlinked { continue; }
        f.result.clear();
        if f.code[..] == "NUMPAGES" {
            var tmp: u8[>..] = [];
            format(tmp, max(1, total_pages));
            f.result.append(tmp[..min(tmp.len, 128)]);
        } else if f.code[..] == "PAGE" {
            var tmp: u8[>..] = [];
            format(tmp, d.section.page_num_start);
            f.result.append(tmp[..min(tmp.len, 128)]);
        } else if f.code[..] == "DATE" {
            f.result.append(d.date_str[..]);
        } else if f.code[..] == "AUTHOR" {
            f.result.append(d.author[..]);
        } else if f.code[..] == "TITLE" {
            f.result.append(d.title[..]);
        }
        d.fields[i] = f;
        updated++;
    }
    return updated;
}

fn set_field_locked(d: WriterDocument&, field_id: i64, locked: bool) -> bool {
    for i in d.fields.len {
        if d.fields[i].id == field_id && !d.fields[i].unlinked {
            var f = d.fields[i];
            f.locked = locked;
            d.fields[i] = f;
            return true;
        }
    }
    return false;
}

fn unlink_field(d: WriterDocument&, field_id: i64) -> bool {
    for i in d.fields.len {
        if d.fields[i].id == field_id {
            var f = d.fields[i];
            f.unlinked = true;
            f.locked = false;
            d.fields[i] = f;
            return true;
        }
    }
    return false;
}

// Footnotes & Endnotes
fn add_note(d: WriterDocument&, is_endnote: bool, anchor_block: i64, text: const u8[:]) -> i64 {
    let id = d.notes.len + 1;
    var n = NoteItem { id: id, is_endnote: is_endnote, anchor_block: anchor_block, .. };
    n.text.append(text[..min(text.len, 256)]);
    d.notes.push(n);
    return id;
}

// Track Changes with formal-policy-guarded accept/reject and immutable audit trail
fn add_revision(d: WriterDocument&, kind: i64, author: const u8[:], ts: const u8[:], text: const u8[:]) -> i64 {
    let id = d.revisions.len + 1;
    var r = RevisionItem { id: id, kind: kind, status: REV_PENDING, .. };
    r.author.append(author[..min(author.len, 64)]);
    r.timestamp.append(ts[..min(ts.len, 32)]);
    r.text.append(text[..min(text.len, 256)]);
    d.revisions.push(r);
    return id;
}

fn decide_revision(d: WriterDocument&, rev_id: i64, accept: bool, reviewer: const u8[:]) -> bool {
    for i in d.revisions.len {
        if d.revisions[i].id == rev_id {
            if !policy::revision_decision_allowed(d.revisions[i].status) { return false; }
            var r = d.revisions[i];
            r.status = if accept { REV_ACCEPTED } else { REV_REJECTED };
            d.revisions[i] = r;
            var ar = AuditRecord { rev_id: rev_id, decision: r.status, .. };
            ar.reviewer.append(reviewer[..min(reviewer.len, 64)]);
            d.audit_trail.push(ar);
            return true;
        }
    }
    return false;
}

// Comments & Replies
fn add_comment(d: WriterDocument&, author: const u8[:], anchor: const u8[:], text: const u8[:]) -> i64 {
    let id = d.comments.len + 1;
    var c = CommentItem { id: id, .. };
    c.author.append(author[..min(author.len, 64)]);
    c.anchor_path.append(anchor[..min(anchor.len, 64)]);
    c.text.append(text[..min(text.len, 256)]);
    d.comments.push(c);
    return id;
}

fn reply_comment(d: WriterDocument&, comment_id: i64, author: const u8[:], text: const u8[:]) -> bool {
    for c in d.comments {
        if c.id == comment_id && !c.deleted {
            var rep = CommentReply { comment_id: comment_id, .. };
            rep.author.append(author[..min(author.len, 64)]);
            rep.text.append(text[..min(text.len, 256)]);
            d.replies.push(rep);
            return true;
        }
    }
    return false;
}

fn set_comment_resolved(d: WriterDocument&, comment_id: i64, resolved: bool) -> bool {
    for i in d.comments.len {
        if d.comments[i].id == comment_id && !d.comments[i].deleted {
            var c = d.comments[i];
            c.resolved = resolved;
            d.comments[i] = c;
            return true;
        }
    }
    return false;
}

// Mail Merge filter predicate: op in {"eq", "neq", "contains"}
fn mail_merge_matches(field_value: const u8[:], op: const u8[:], expected: const u8[:]) -> bool {
    if op == "eq" { return field_value == expected; }
    if op == "neq" { return field_value != expected; }
    if op == "contains" { return find(field_value, expected) >= 0; }
    return false;
}

// Escape ASCII text for PDF literal string (...)
fn append_pdf_literal(out: u8[>..]&, s: const u8[:]) {
    out.push('(');
    for ch in s {
        if ch == '(' || ch == ')' || ch == '\\' { out.push('\\'); out.push(ch); }
        else if ch >= 32 && ch <= 126 { out.push(ch); }
        else { out.push(' '); }
    }
    out.push(')');
}

// Export WriterDocument to a standards-compliant searchable PDF 1.4 byte stream.
fn export_searchable_pdf(d: const WriterDocument&, out: u8[>..]&) -> bool {
    out.clear();
    var lr = layout::LayoutResult { .. };
    if !paginate_doc(d, lr) { return false; }
    let pages = max(1, lr.pages.len);
    // Page size in PDF points (72 pt / 96 px = 0.75)
    let pw_pt = (d.section.width_px * 3) / 4;
    let ph_pt = (d.section.height_px * 3) / 4;

    var offsets: i64[>..] = [];
    out.append("%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");

    // Object 1: Catalog
    offsets.push(out.len);
    out.append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");

    // Object 2: Pages tree (page objects start at 4, pairs of (Page, Content))
    offsets.push(out.len);
    out.append("2 0 obj\n<< /Type /Pages /Kids [");
    for p in pages {
        if p > 0 { out.push(' '); }
        format(out, 4 + p * 2);
        out.append(" 0 R");
    }
    out.append("] /Count ");
    format(out, pages);
    out.append(" >>\nendobj\n");

    // Object 3: Standard Helvetica Font
    offsets.push(out.len);
    out.append("3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n");

    // Per-page objects (Page + Content stream with searchable BT..ET text)
    for p in pages {
        let page_obj = 4 + p * 2;
        let content_obj = page_obj + 1;
        offsets.push(out.len);
        format(out, page_obj);
        out.append(" 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ");
        format(out, pw_pt); out.push(' '); format(out, ph_pt);
        out.append("] /Resources << /Font << /F1 3 0 R >> >> /Contents ");
        format(out, content_obj);
        out.append(" 0 R >>\nendobj\n");

        var stream: u8[>..] = [];
        stream.append("BT\n/F1 12 Tf\n");
        var y_pt = ph_pt - 72;
        for pi in lr.placements.len {
            let pl = lr.placements[pi];
            if pl.page_index != p { continue; }
            if pl.block_id >= 0 && pl.block_id < d.blocks.len {
                let b = d.blocks[pl.block_id];
                let txt = d.text_pool[b.text_off..b.text_off + b.text_len];
                if txt.len > 0 {
                    stream.append("1 0 0 1 72 ");
                    format(stream, max(48, y_pt));
                    stream.append(" Tm ");
                    append_pdf_literal(stream, txt);
                    stream.append(" Tj\n");
                    y_pt -= 18;
                }
            }
        }
        stream.append("ET\n");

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
