// Reconstruct a typed view from the shared roots. Only edits keep the mutable
// document, and the store is replaced once the whole operation has succeeded.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .yjs_v1;
import .replica;
import .replica_pdf;
import .replica_document;
import .replica_presentation;
import .replica_sheet;

const PROJECTION_LIMIT: const u8[:] = "office.collaboration.projection_too_large";
const NOT_INITIALIZED: const u8[:] = "office.collaboration.not_initialized";
const UNSUPPORTED_PROJECTION: const u8[:] = "office.collaboration.projection_unsupported";

fn open_projection(rep: const ReplicaStore&, doc: ycrdt::YDoc&) -> const u8[:] {
    if !restore_document(rep,doc) { return "office.collaboration.invalid_store"; }
    let issue = replica_identity(doc,rep.ns[..],rep.artifact_id[..],rep.kind[..]);
    if issue.len > 0 { return issue; }
    let meta = ycrdt::named(rep.ns[..],"metadata");
    let boot = ycrdt::named(rep.ns[..],"bootstrap.initializers");
    var count = 0;
    for it in doc.items {
        if !it.deleted && !it.has_sub && ycrdt::belongs(it,boot) { count++; }
    }
    let init = ycrdt::map_index(doc,meta,"initialized");
    if count > 1 { return "office.collaboration.bootstrap_ambiguous"; }
    if init < 0 || doc.items[init].any_kind != 120 { return NOT_INITIALIZED; }
    if count != 1 || ycrdt::map_index(doc,meta,"artifactId") < 0 || ycrdt::map_index(doc,meta,"kind") < 0 ||
       ycrdt::map_index(doc,meta,"version") < 0 || ycrdt::map_index(doc,meta,"protocol") < 0 {
        return "office.collaboration.metadata_invalid";
    }
    return "";
}

fn project_content(rep: const ReplicaStore&, out: u8[>..]&, vector: u8[>..]&) -> const u8[:] {
    var doc = ycrdt::YDoc { .. };
    let issue = open_projection(rep,doc);
    if issue.len > 0 { return issue; }
    var sv = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(doc,sv);
    yjs::sv_encode(sv,vector);
    let ns = rep.ns[..];
    let kind = rep.kind[..];
    if kind == "spreadsheet" { return project_sheet(doc,ns,out); }
    if kind == "document" { return project_document(doc,ns,out); }
    if kind == "pdf" { return project_pdf(doc,ns,out); }
    if kind == "presentation" { return project_presentation(doc,ns,out); }
    if kind != "markdown" { return UNSUPPORTED_PROJECTION; }
    let parent = ycrdt::named(ns,"markdown.source");
    var text: u8[>..] = [];
    ycrdt::ydoc_read_text(doc,parent.name[..],text);
    if text.len > MAX_MESSAGE { return PROJECTION_LIMIT; }
    out.append("{\"kind\":\"markdown\",\"source\":");
    json::format_string(out,text[..]);
    out.append(",\"slices\":[");
    var line = 0;
    var begin = 0;
    var cursor = 0;
    // Only LF ends a slice. A preceding CR belongs to the line, and a
    // trailing LF leaves an addressable empty final slice.
    for i in (text.len+1) {
        if i < text.len && text[i] != '\n' { continue; }
        if line >= 1048576 { return PROJECTION_LIMIT; }
        let end = cursor+grapheme::utf16_len(text[begin..i]);
        if line > 0 { out.push(','); }
        format(out,"{\"index\":",line,",\"startUtf16\":",cursor,",\"endUtf16\":",end,",\"text\":");
        json::format_string(out,text[begin..i]);
        out.push('}');
        line++;
        cursor = end+1;
        begin = i+1;
    }
    out.append("]}");
    return "";
}

fn find_structured(rep: const ReplicaStore&, needle: const u8[:], limit: i64,
                   out: u8[>..]&, total: i64&) -> const u8[:] {
    var doc = ycrdt::YDoc { .. };
    let issue = open_projection(rep,doc);
    if issue == NOT_INITIALIZED {
        if rep.kind[..] == "pdf" { return "office.collaboration.content_invalid"; }
        out.append("{\"search\":");
        json::format_string(out,needle);
        out.append(",\"matchCount\":0,\"truncated\":false,\"matches\":[]}");
        return "";
    }
    if issue.len > 0 { return issue; }
    if rep.kind[..] == "document" {
        // Earlier stores kept paragraphs in one Markdown text root.
        let source = ycrdt::named(rep.ns[..],"markdown.source");
        let content = ycrdt::named(rep.ns[..],"document.content");
        var flat = false;
        for it in doc.items {
            if ycrdt::belongs(it,content) { flat = false; break; }
            if ycrdt::belongs(it,source) { flat = true; }
        }
        if flat { return UNSUPPORTED_PROJECTION; }
        return find_document(doc,rep.ns[..],needle,limit,out,total);
    }
    if rep.kind[..] == "spreadsheet" { return find_sheet(doc,rep.ns[..],needle,limit,out,total); }
    if rep.kind[..] == "pdf" { return find_pdf(doc,rep.ns[..],needle,limit,out,total); }
    if rep.kind[..] == "presentation" { return find_presentation(doc,rep.ns[..],needle,limit,out,total); }
    return UNSUPPORTED_PROJECTION;
}
