// Extended pure-K SDK capabilities for Aster host cutover:
// - Non-destructive in-memory DOCX mail merge
// - Selective PDF page subset export
// - Structured collaboration presence payload encoding/validation
// - Derived formula change event emission
namespace office;
import std;
import json;
import koffice_opc;
import koffice_docx;
import koffice_pdf;
import .runtime;

// Execute a {{key}} template mail merge on an open DOCX session without mutating the session.
fn mail_merge(rt: const OfficeRuntime&, id: i64, data_json: const u8[:], out_docx: u8[>..]&) -> i64 {
    let idx = locate(rt, id);
    if idx < 0 { return INVALID_HANDLE; }
    let s = rt.sessions[idx];
    if s.kind[..] != "docx" { return INVALID_ARGUMENT; }
    if data_json.len == 0 { return INVALID_ARGUMENT; }
    let raw = content(rt, s);
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return INVALID_FILE; }
    var replaced: i64 = 0;
    var result: u8[>..] = [];
    let issue = ooxml_edit::merge_template(book, data_json, replaced, result);
    if issue.len > 0 { return INVALID_ARGUMENT; }
    out_docx.clear();
    if !opc::save_book(book, out_docx) { return NO_EXPORT; }
    return OK;
}

// Export a selected page subset (zero-based indexes) from an open PDF session.
fn pdf_export_pages(rt: const OfficeRuntime&, id: i64, page_indexes: const i64[:], out_pdf: u8[>..]&) -> i64 {
    let idx = locate(rt, id);
    if idx < 0 { return INVALID_HANDLE; }
    let s = rt.sessions[idx];
    if s.kind[..] != "pdf" { return INVALID_ARGUMENT; }
    if page_indexes.len == 0 { return INVALID_ARGUMENT; }
    let raw = content(rt, s);
    var pdoc = pdf::PdfDocument { .. };
    if !pdf::open_bytes(raw, pdoc) { return INVALID_FILE; }
    for pi in page_indexes {
        if pi < 0 || pi >= pdoc.pages.len { return INVALID_ARGUMENT; }
    }
    out_pdf.clear();
    if !pdf::export_pages(pdoc, 0, page_indexes.len, out_pdf, page_indexes) { return NO_EXPORT; }
    return OK;
}

// Emit a DerivedChanged host notification event for an open XLSX session.
fn notify_derived_change(rt: OfficeRuntime&, id: i64) -> i64 {
    let idx = locate(rt, id);
    if idx < 0 { return INVALID_HANDLE; }
    let s = rt.sessions[idx];
    if s.kind[..] != "xlsx" { return INVALID_ARGUMENT; }
    emit(rt, s, "DerivedChanged");
    return OK;
}

// Encode a structured collaboration presence payload (aligned with koffice_collab/session_presence.k).
fn encode_presence(actor_id: const u8[:], kind: const u8[:], activity: const u8[:],
                   anchor: i64, head: i64, out_json: u8[>..]&) -> bool {
    if actor_id.len == 0 || actor_id.len > 64 || anchor < 0 || head < 0 { return false; }
    if kind != "docx" && kind != "xlsx" && kind != "pptx" && kind != "md" && kind != "pdf" { return false; }
    if activity != "editing" && activity != "viewing" && activity != "idle" { return false; }
    out_json.clear();
    out_json.append("{\"schemaVersion\":1,\"actorId\":");
    json::format_string(out_json, actor_id);
    out_json.append(",\"kind\":");
    json::format_string(out_json, kind);
    out_json.append(",\"activity\":");
    json::format_string(out_json, activity);
    format(out_json, ",\"anchor\":", anchor, ",\"head\":", head, "}");
    return true;
}

fn check_presence(raw_json: const u8[:]) -> bool {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let obj, err = json::parse(raw_json, nodes, decoded);
    if err.len != 0 { return false; }
    guard obj else { return false; }
    let sv, ok_sv = json::as_i64(json::member(obj, "schemaVersion"));
    let actor, ok_a = json::as_string(json::member(obj, "actorId"));
    let kind, ok_k = json::as_string(json::member(obj, "kind"));
    let act, ok_act = json::as_string(json::member(obj, "activity"));
    let anchor, ok_an = json::as_i64(json::member(obj, "anchor"));
    let head, ok_h = json::as_i64(json::member(obj, "head"));
    if !ok_sv || sv != 1 || !ok_a || actor.len == 0 || !ok_k || !ok_act || !ok_an || !ok_h { return false; }
    if anchor < 0 || head < 0 { return false; }
    return (kind == "docx" || kind == "xlsx" || kind == "pptx" || kind == "md" || kind == "pdf") &&
           (act == "editing" || act == "viewing" || act == "idle");
}
